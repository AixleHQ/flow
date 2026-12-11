# frozen_string_literal: true

require "test_helper"

class WorkspaceOnboardingFormTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup { @user = create(:user, email: "dana@acme-robotics.example") }

  def form(**attrs)
    WorkspaceOnboardingForm.new(
      user: @user,
      **{ name: "Acme Robotics", email_domain: "acme-robotics.example" }.merge(attrs)
    )
  end

  # A stranger's form: no account yet, and the address is whatever they typed.
  def stranger(**attrs)
    WorkspaceOnboardingForm.new(
      **{ name: "Acme Robotics", email: "dana@northwind.example" }.merge(attrs)
    )
  end

  # The whole reason the limit is set here: a company made anywhere else may
  # have none, and one that signs itself up may not — no limit is unbilled.
  test "creates the company on the trial, an owner membership and the trial's one worker together" do
    built = form
    assert built.save(@user), built.errors.full_messages.to_sentence

    company = built.company
    assert_equal "Acme Robotics", company.name
    assert company.billing_trialing?
    assert_equal "owner", @user.company_memberships.find_by(company: company).role
    assert_equal 1, SessionConcurrencyLimit.for_company(company.id)
  end

  test "a name is required" do
    assert_not form(name: " ").save(@user)
  end

  # Otherwise anyone could claim a domain they have no address at, and every
  # later sign-in from it would auto-join the workspace they built.
  test "the domain must be the one the address is at" do
    built = form(email_domain: "someone-else.example")

    assert_not built.save(@user)
    assert_includes built.errors[:email_domain].to_sentence, "your own email address"
  end

  test "a domain that already has a workspace is refused" do
    create(:company, email_domain: "acme-robotics.example")

    built = form

    assert_not built.save(@user)
    assert_includes built.errors[:email_domain].to_sentence, "already has a workspace"
  end

  # The controller lets a live subscription past REGISTRATION_ENABLED, and a
  # closing one is live. A workspace made on it would be blocked from birth,
  # waiting on a confirmation that cannot come.
  test "a Marketplace subscription that is closing or ended cannot take a workspace" do
    built = stranger(email_domain: "northwind.example", marketplace_license: create(:marketplace_license, :ending))

    assert_not built.save(built.owner_for(nil))
    assert_includes built.errors[:base].to_sentence, "has ended"
    assert_not Company.exists?(email_domain: "northwind.example")
  end

  test "the domain defaults to the address they signed in with" do
    assert_equal "acme-robotics.example", WorkspaceOnboardingForm.new(user: @user).email_domain
  end

  # Someone signed in does not get to name an address: theirs is the one they
  # proved, whatever the form body says.
  test "a signed-in person cannot sign up as somebody else" do
    built = form(email: "attacker@evil.example")

    assert_equal "dana@acme-robotics.example", built.email
  end

  test "a refused save leaves nothing behind" do
    assert_no_difference [ "Company.count", "CompanyMembership.count", "SessionConcurrencyLimit.count" ] do
      form(name: " ").save(@user)
    end
  end

  # Company's own rules still apply; the form reports them rather than raising.
  test "a company validation surfaces as a form error" do
    built = form(email_domain: "admin.com")

    assert_not built.save(@user)
    assert_not_empty built.errors
  end

  # ── A stranger, whose account does not exist yet ───────────────────────────

  test "the domain comes from the address a stranger typed" do
    assert_equal "northwind.example", stranger.email_domain
  end

  test "an address is required when nobody is signed in" do
    built = stranger(email: nil)

    assert_not built.valid?
    assert_includes built.errors[:email].to_sentence, "blank"
  end

  test "something that is not an address is refused" do
    built = stranger(email: "dana at northwind")

    assert_not built.valid?
    assert_includes built.errors[:email].to_sentence, "is not an email address"
  end

  test "an address whose domain has no dot is refused" do
    built = stranger(email: "dana@2005")

    assert_not built.valid?
    assert_includes built.errors[:email].to_sentence, "is not an email address"
  end

  test "a malformed address reports a single error" do
    built = stranger(email: "foo")

    assert_not built.valid?
    assert_equal [ "is not an email address" ], built.errors[:email]
  end

  # The allowance is chosen by the path that creates a company, never by the
  # column: one that stopped after a hundred worker-hours because a default said
  # so would be a surprise nobody would connect to anything.
  test "a company that signs itself up starts on the free allowance" do
    built = stranger
    built.save(built.owner_for(nil))

    assert built.company.billing_trialing?
  end

  test "a company made by a path that does not choose does not" do
    assert create(:company).billing_active?
    assert Company.new.billing_active?, "the column default must not start a trial"
  end

  test "it creates the account along with the workspace" do
    built = stranger

    assert_difference "User.count", 1 do
      assert built.save(built.owner_for(nil)), built.errors.full_messages.to_sentence
    end

    owner = User.find_by(email: "dana@northwind.example")
    assert_equal "owner", owner.company_memberships.find_by(company: built.company).role
  end

  # A person who already has an account but no workspace signs up as themselves,
  # rather than colliding on email uniqueness.
  test "an existing account owns the workspace rather than a second one" do
    existing = create(:user, email: "dana@northwind.example")
    built = stranger

    assert_no_difference "User.count" do
      assert built.save(built.owner_for(existing)), built.errors.full_messages.to_sentence
    end
    assert_equal existing, built.company.company_memberships.first.user
  end

  # The account is written inside the same transaction as the company, so a
  # signup that fails on the last step does not leave a stray person behind.
  test "a refused save leaves no account behind either" do
    built = stranger(name: " ")

    assert_no_difference "User.count" do
      assert_not built.save(built.owner_for(nil))
    end
  end

  # Claiming a domain takes it from everyone else at it, and at a public service
  # that is everyone. The first Gmail signup would own Gmail.
  test "a public mail service cannot be claimed" do
    built = stranger(email: "dana@gmail.com")

    assert_not built.valid?
    assert_includes built.errors[:email_domain].to_sentence, "public email service"
  end

  test "the same goes for someone already signed in" do
    user = create(:user, email: "dana@yandex.ru")
    built = WorkspaceOnboardingForm.new(user: user, name: "Acme")

    assert_not built.valid?
    assert_includes built.errors[:email_domain].to_sentence, "public email service"
  end

  test "an organisation's own domain is not a public mail service" do
    assert stranger(email: "dana@northwind.example").valid?
  end

  test "it names the account from the address" do
    assert_equal "Dana", stranger.name_from_email
    assert_equal "Dana Scully", stranger(email: "dana.scully@northwind.example").name_from_email
  end

  def configure_feedback_channel
    Settings.stubs(:feedback).returns(
      Hashie::Mash.new(slack_bot_token: "xoxb-feedback-bot", slack_channel_id: "C0FEEDBACK")
    )
  end

  def announced_texts
    enqueued_jobs.select { |job| job[:job] == Feedback::SlackPostJob }.map { |job| job.fetch(:args).first }
  end

  def announced_text = announced_texts.sole

  test "the feedback channel hears of the company, as a signup by its owner" do
    configure_feedback_channel
    built = stranger

    assert built.save(built.owner_for(nil)), built.errors.full_messages.to_sentence

    text = announced_text
    assert_includes text, "*Tenant ID:* #{built.company.id}"
    assert_includes text, "*Source:* Self-serve signup"
    assert_includes text, "dana@northwind.example"
  end

  test "a Marketplace buyer's company is announced as one, and as paying through AWS" do
    configure_feedback_channel
    built = stranger(email_domain: "northwind.example", marketplace_license: create(:marketplace_license, :active))

    assert built.save(built.owner_for(nil)), built.errors.full_messages.to_sentence

    tenant, paying = announced_texts
    assert_includes tenant, "*Source:* AWS Marketplace signup"
    assert_includes paying, "*💳 New paying customer: Acme Robotics*"
    assert_includes paying, "*Payer:* AWS Marketplace\n"
    assert_includes paying, "*Paid by:* Dana (dana@northwind.example)\n"
  end

  # It pays once AWS confirms the agreement (Billing::MarketplaceEvents).
  test "a Marketplace workspace still waiting on AWS is not announced as paying yet" do
    configure_feedback_channel
    built = stranger(email_domain: "northwind.example", marketplace_license: create(:marketplace_license))

    assert built.save(built.owner_for(nil)), built.errors.full_messages.to_sentence

    assert_includes announced_text, "*Source:* AWS Marketplace signup"
  end

  test "a refused save announces nothing" do
    configure_feedback_channel
    create(:company, email_domain: "acme-robotics.example")

    assert_not form.save(@user)
    assert_no_enqueued_jobs only: Feedback::SlackPostJob
  end
end
