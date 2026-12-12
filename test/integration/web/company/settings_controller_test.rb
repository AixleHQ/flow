# frozen_string_literal: true

require "test_helper"

class Web::Company::SettingsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :owner, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    sign_in_as(@user)
  end

  def limit_for(company) = SessionConcurrencyLimit.find_by(scope_type: "Company", scope_id: company.id)

  def with_mode(mode)
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: mode))
  end

  def self_hosted! = with_mode(Deployment::SELF_HOSTED)
  def saas! = with_mode(Deployment::SAAS)
  def marketplace! = with_mode(Deployment::AWS_MARKETPLACE)

  test "show renders the settings page" do
    get company_settings_path

    assert_inertia_page "Company/Settings/SettingsPage"
  end

  test "show reports the company's capacity and how its projects spent it" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 20)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 6)

    get company_settings_path

    assert_inertia_props do |props|
      assert_equal 20, props[:capacity][:maxSessions]
      assert_equal 6, props[:capacity][:reserved]
      assert_equal 14, props[:capacity][:available]
      assert_equal [ @project.name ], props[:capacity][:allocations].map { |a| a[:name] }
    end
  end

  test "show says when the projects' reservations are paused" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 8)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 6)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)

    get company_settings_path

    assert_inertia_props do |props|
      assert props[:capacity][:reservationsPaused]
      assert_equal 4, props[:capacity][:effectiveLimit]
      assert_equal 6, props[:capacity][:reserved]
    end
  end

  test "an admin updates the company's branding" do
    patch company_settings_path, params: { company: { display_name: "Acme Robotics" } }

    assert_response :redirect
    assert_equal "Acme Robotics", @company.reload.display_name
  end

  # == logo ==

  def png_upload
    Rack::Test::UploadedFile.new(
      Rails.root.join("test/fixtures/files/logo.png"), "image/png"
    )
  end

  test "an admin uploads a logo" do
    patch company_settings_path, params: { company: { display_name: "Acme", logo: png_upload } }

    assert_response :redirect
    assert @company.reload.logo.present?, "the attachment must survive the save"
  end

  # Shrine's remove_attachment plugin is not loaded, so clearing is our own flag.
  test "an admin removes the logo" do
    patch company_settings_path, params: { company: { display_name: "Acme", logo: png_upload } }
    assert @company.reload.logo.present?

    patch company_settings_path, params: { company: { display_name: "Acme", remove_logo: "true" } }

    assert_nil @company.reload.logo
  end

  test "a save that does not mention the logo leaves it alone" do
    patch company_settings_path, params: { company: { display_name: "Acme", logo: png_upload } }

    patch company_settings_path, params: { company: { display_name: "Renamed" } }

    assert @company.reload.logo.present?
  end

  # MIME comes from the bytes, not the client's Content-Type, so a mislabelled
  # upload is refused rather than stored.
  test "a file that is not an image is refused" do
    file = Rack::Test::UploadedFile.new(
      Rails.root.join("test/fixtures/files/not-an-image.txt"), "image/png"
    )

    patch company_settings_path, params: { company: { display_name: "Acme", logo: file } }

    assert_nil @company.reload.logo
    assert_nil @company.display_name, "a refused logo must roll the rest of the save back"
  end

  # == session capacity ==

  # "Unlimited" has no encoding in a metering record, so where the installation
  # meters itself to AWS a company cannot be left without a number.
  test "a marketplace admin may not clear the limit" do
    marketplace!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)

    patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "" }

    assert_equal 12, limit_for(@company)&.max_sessions
    assert_match(/cannot be left empty/, Array(session["inertia_errors"][:capacity]).to_sentence)
  end

  test "a marketplace admin may still change the limit" do
    marketplace!

    patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "30" }

    assert_equal 30, limit_for(@company)&.max_sessions
  end

  test "a marketplace admin is told the fewest workers the installation allows" do
    marketplace!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)

    patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "2" }

    assert_equal 12, limit_for(@company)&.max_sessions
    assert_match(/must be at least 3/, Array(session["inertia_errors"][:capacity]).to_sentence)

    get company_settings_path

    assert_inertia_props { |props| assert_equal 3, props[:capacity][:minimum] }
  end

  # Every other path that clears a limit is stopped in the model, so the console
  # and the admin form are covered by the same rule as the form above.
  test "the row itself refuses to be destroyed in marketplace mode" do
    marketplace!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)
    row = SessionConcurrencyLimit.find_by(scope_type: "Company", scope_id: @company.id)

    assert_not row.destroy

    assert_equal 12, limit_for(@company)&.max_sessions
  end


  test "a self-hosted admin sets the company's session limit" do
    self_hosted!

    patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "12" }

    assert_equal 12, limit_for(@company)&.max_sessions
  end

  # Raising it raises what they are charged for, so the number costs them what it
  # gives them — which is why this is theirs to set in every deployment.
  test "where we host, the page speaks of guarantees, counting only projects that have one" do
    saas!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 8)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: nil, guaranteed_sessions: 2)
    SessionConcurrencyLimit.set!(scope: create(:project, company: @company, owner: @user), max_sessions: 5, guaranteed_sessions: nil)

    get company_settings_path

    assert_inertia_props do |props|
      assert props[:capacity][:split]
      assert_equal 2, props[:capacity][:reserved]
      assert_equal [ [ @project.name, 2 ] ], props[:capacity][:allocations].map { |a| a.values_at(:name, :guaranteedSessions) }
    end
  end

  test "a saas admin sets their own company's session limit" do
    saas!

    patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "12" }

    assert_equal 12, limit_for(@company)&.max_sessions
  end

  test "a paying company's new number of workers is posted to the feedback channel with who set it" do
    saas!
    slack = stub_slack_client!
    Settings.stubs(:feedback).returns(Hashie::Mash.new(slack_bot_token: "xoxb-feedback-bot", slack_channel_id: "C0FEEDBACK"))
    @company.update!(stripe_customer_id: "cus_acme")
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 3)

    perform_enqueued_jobs do
      patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "8" }
    end

    text = slack.posted_messages.sole[:text]
    assert_includes text, "*Workers:* 3 → 8\n"
    assert_includes text, "*Changed by:* #{@user.name} (#{@user.email})\n"
    assert_includes text, "*All paying workers:* 8 across 1 company"
  end

  test "a number rolled back with the rest of a refused save is not posted" do
    saas!
    slack = stub_slack_client!
    Settings.stubs(:feedback).returns(Hashie::Mash.new(slack_bot_token: "xoxb-feedback-bot", slack_channel_id: "C0FEEDBACK"))
    @company.update!(stripe_customer_id: "cus_acme")
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 3)

    file = Rack::Test::UploadedFile.new(Rails.root.join("test/fixtures/files/not-an-image.txt"), "image/png")

    perform_enqueued_jobs do
      patch company_settings_path, params: { company: { logo: file }, capacity: "8" }
    end

    assert_equal 3, limit_for(@company).max_sessions
    assert_empty slack.posted_messages
  end

  # Clearing is the one move that lowers the bill without lowering the capacity,
  # so it is ours to grant from the admin and not theirs to take.
  test "a saas admin may not clear the limit" do
    saas!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)

    patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "" }

    assert_equal 12, limit_for(@company)&.max_sessions
    assert_match(/cannot be left empty/, Array(session["inertia_errors"][:capacity]).to_sentence)
  end

  test "a saas admin is offered the field" do
    saas!

    get company_settings_path

    assert_inertia_props { |props| assert props[:capacity][:canManage] }
  end

  test "a company on the free trial may not change its limit" do
    saas!
    @company.update!(billing_state: "trialing")
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 1)

    patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "12" }

    assert_equal 1, limit_for(@company)&.max_sessions
    assert_match(/free trial runs one worker/, Array(session["inertia_errors"][:capacity]).to_sentence)
  end

  test "a company whose trial has ended may not change its limit either" do
    saas!
    @company.update!(billing_state: "blocked", billing_block_reason: "allowance")
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 1)

    patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "5" }

    assert_equal 1, limit_for(@company)&.max_sessions
    assert_match(/free trial runs one worker/, Array(session["inertia_errors"][:capacity]).to_sentence)
  end

  test "a company on the free trial is shown its one worker, not offered the field" do
    saas!
    @company.update!(billing_state: "trialing")

    get company_settings_path

    assert_inertia_props do |props|
      assert_not props[:capacity][:canManage]
      assert_equal 1, props[:capacity][:trialWorkers]
    end
  end

  # Nobody pays for a company we carry, so raising its number would cost its
  # admins nothing.
  test "the admin of a company we carry may not change its limit" do
    saas!
    @company.update!(managed_by_aixle: true)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 2)

    patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "12" }

    assert_equal 2, limit_for(@company)&.max_sessions
    assert_match(/administrator can change/, Array(session["inertia_errors"][:capacity]).to_sentence)
  end

  test "the admin of a company we carry is shown the limit, not offered the field" do
    saas!
    @company.update!(managed_by_aixle: true)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 2)

    get company_settings_path

    assert_inertia_props do |props|
      assert_equal false, props[:capacity][:canManage] # rubocop:disable Minitest/RefuteFalse
      assert_equal 2, props[:capacity][:maxSessions]
    end
  end

  # Nothing is invoiced in a self-hosted installation, so an unbounded company
  # there costs nobody anything and the operator may say so.
  test "a self-hosted admin may clear the limit" do
    self_hosted!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)

    patch company_settings_path, params: { company: { display_name: "Acme" }, capacity: "" }

    assert_nil limit_for(@company)
  end

  test "a refused capacity rolls back the rest of the save" do
    self_hosted!

    patch company_settings_path, params: { company: { display_name: "Renamed" }, capacity: "0" }

    assert_nil @company.reload.display_name, "the name must not survive a refused save"
    assert_nil limit_for(@company)
  end

  test "the page says whether the installation bills for the worker count" do
    saas!
    get company_settings_path
    assert_inertia_props { |props| assert props[:capacity][:billed] }

    self_hosted!
    get company_settings_path
    assert_inertia_props { |props| assert_not props[:capacity][:billed] }
  end

  # The worker count is what the company is billed for, so it is the owners' to set.
  test "an admin who is not an owner may not change the worker count, and is told why" do
    saas!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)
    admin = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(admin)

    get company_settings_path
    assert_inertia_props { |props| assert_not props[:capacity][:canManage] }

    patch company_settings_path, params: { capacity: "8" }

    assert_equal 4, limit_for(@company)&.max_sessions
    assert_match(/Only an owner of #{@company.name} can change the number of workers/,
                 Array(session["inertia_errors"][:capacity]).to_sentence)
  end

  test "an admin who is not an owner may not turn on joining by domain" do
    admin = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(admin)

    patch company_settings_path, params: { company: { display_name: "Renamed", auto_accept_users: "1" } }

    assert_equal "Renamed", @company.reload.display_name
    assert_not @company.auto_accept_users?
  end

  test "saving the worker count alone records who changed it, from and to" do
    saas!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)

    patch company_settings_path, params: { capacity: "8" }

    assert_equal 8, limit_for(@company)&.max_sessions
    assert_equal "Workers set to 8", flash[:notice]
    audit = Audit.find_by!(auditable: @company, action: "workers_changed")
    assert_equal @user, audit.user
    assert_equal({ "max_sessions" => [ 4, 8 ] }, audit.audited_changes)
  end

  test "an unchanged worker count records nothing" do
    saas!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)

    patch company_settings_path, params: { capacity: "4" }

    assert_not Audit.exists?(auditable: @company, action: "workers_changed")
  end

  # An update that does not submit the field must leave the limit alone, or
  # saving a logo would silently exempt the company from billing.
  test "an update without the field leaves the limit untouched" do
    self_hosted!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)

    patch company_settings_path, params: { company: { display_name: "Acme" } }

    assert_equal 12, limit_for(@company)&.max_sessions
  end
end
