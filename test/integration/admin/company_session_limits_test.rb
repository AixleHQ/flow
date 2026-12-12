# frozen_string_literal: true

require "test_helper"

# A company's session limit is the number the installation sells, so it is set
# where a company is administered rather than on the queue's own page. It is
# stored as a SessionConcurrencyLimit row and reached through a virtual attribute
# on Company, which is what lets the admin form carry it like any other field.
class Admin::CompanySessionLimitsTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @admin = create(:user, :super_admin, :onboarding_completed, company: @company,
                    password: AuthHelper::TEST_PASSWORD)
    sign_in_as(@admin)
    with_scope_defaults(project: 1)
  end

  def limit_row
    SessionConcurrencyLimit.find_by(scope_type: "Company", scope_id: @company.id)
  end

  def reserved_project
    create(:project, company: @company, owner: create(:user, company: @company))
  end

  def with_mode(mode)
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: mode))
  end

  # Absence means unbounded AND unbilled, and the index is where both are
  # readable at a glance — so a company nobody is invoiced for stops being
  # visible only by not appearing somewhere else.
  test "the index marks a company with no limit as unbilled in the hosted product" do
    with_mode(Deployment::SAAS)

    get admin_companies_path

    assert_response :success
    assert_match(/No limit — unbilled/, response.body)
  end

  # A self-hosted installation invoices nobody, so an unbounded company there is
  # ordinary rather than a number going uncharged.
  test "the index does not call it unbilled when nothing is invoiced" do
    with_mode(Deployment::SELF_HOSTED)

    get admin_companies_path

    assert_response :success
    assert_no_match(/unbilled/, response.body)
  end

  test "the index shows the limit a company does have" do
    with_mode(Deployment::SAAS)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 42)

    get admin_companies_path

    assert_select "td.cell-data--company-capacity-field", text: "42"
  end

  test "the index reads every company's limit in one query" do
    with_mode(Deployment::SAAS)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 41)
    SessionConcurrencyLimit.set!(scope: create(:company), max_sessions: 43)
    SessionConcurrencyLimit.set!(scope: create(:company), max_sessions: 47)
    create(:company)

    assert_queries_match(/FROM "session_concurrency_limits"/, count: 1) { get admin_companies_path }

    assert_response :success
    %w[41 43 47].each { |limit| assert_select "td.cell-data--company-capacity-field", text: limit }
    assert_match(/No limit — unbilled/, response.body)
  end

  test "the show page reports the company's limit" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)

    get admin_company_path(@company)

    assert_response :success
    assert_match(/12/, response.body)
  end

  test "setting a limit writes the row" do
    patch admin_company_path(@company), params: {
      company: { name: @company.name, email_domain: @company.email_domain, session_concurrency_limit: "9" }
    }

    assert_equal 9, limit_row&.max_sessions
  end

  test "changing a paying company's limit is posted to the feedback channel as the operator's" do
    with_mode(Deployment::SAAS)
    slack = stub_slack_client!
    Settings.stubs(:feedback).returns(Hashie::Mash.new(slack_bot_token: "xoxb-feedback-bot", slack_channel_id: "C0FEEDBACK"))
    @company.update!(stripe_customer_id: "cus_acme")
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)

    perform_enqueued_jobs do
      patch admin_company_path(@company), params: {
        company: { name: @company.name, email_domain: @company.email_domain, session_concurrency_limit: "6" }
      }
    end

    text = slack.posted_messages.sole[:text]
    assert_includes text, "*Workers:* 4 → 6\n"
    assert_includes text, "*Changed by:* #{@admin.name} (#{@admin.email})\n"
  end

  test "changing a limit moves the policy revision so pools recompute their cap" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)
    before = SessionAdmissionPolicy.current.revision

    patch admin_company_path(@company), params: {
      company: { name: @company.name, email_domain: @company.email_domain, session_concurrency_limit: "6" }
    }

    assert_equal 6, limit_row&.max_sessions
    assert_operator SessionAdmissionPolicy.current.revision, :>, before
  end

  # Blank is the exemption, not a limit of zero: the company becomes unbounded,
  # and unbilled — which is only for a company we carry.
  test "clearing the field removes the limit rather than setting it to zero" do
    @company.update!(managed_by_aixle: true)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)

    patch admin_company_path(@company), params: {
      company: { name: @company.name, email_domain: @company.email_domain, session_concurrency_limit: "" }
    }

    assert_nil limit_row
    assert_nil SessionConcurrencyLimit.for_company(@company.id)
  end

  test "clearing the limit of a company that pays is refused where we host" do
    with_mode(Deployment::SAAS)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)

    patch admin_company_path(@company), params: {
      company: { name: @company.name, email_domain: @company.email_domain, session_concurrency_limit: "" }
    }

    assert_response :unprocessable_entity
    assert_match(/required for a company that pays/, response.body)
    assert_equal 4, limit_row.max_sessions
  end

  test "a value that is not a positive whole number is refused on the company" do
    patch admin_company_path(@company), params: {
      company: { name: @company.name, email_domain: @company.email_domain, session_concurrency_limit: "0" }
    }

    assert_nil limit_row, "nothing may be written when the form is refused"
  end

  test "a new company in an AWS Marketplace installation starts at three workers" do
    with_mode(Deployment::AWS_MARKETPLACE)

    get new_admin_company_path

    assert_response :success
    assert_select "input[name='company[session_concurrency_limit]'][value='3'][min='3']"
  end

  test "an AWS Marketplace company cannot be given fewer than three workers" do
    with_mode(Deployment::AWS_MARKETPLACE)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)

    patch admin_company_path(@company), params: {
      company: { name: @company.name, email_domain: @company.email_domain, session_concurrency_limit: "2" }
    }

    assert_response :unprocessable_entity
    assert_match(/must be at least 3 in an AWS Marketplace installation/, response.body)
    assert_equal 4, limit_row.max_sessions
  end

  test "an AWS Marketplace company given fewer workers before the minimum can still be edited" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 2)
    with_mode(Deployment::AWS_MARKETPLACE)

    get edit_admin_company_path(@company)

    assert_select "input[name='company[session_concurrency_limit]'][value='2'][min='2']"

    patch admin_company_path(@company), params: {
      company: { name: "Renamed", email_domain: @company.email_domain, session_concurrency_limit: "2" }
    }

    assert_equal "Renamed", @company.reload.name
    assert_equal 2, limit_row.max_sessions
  end

  # Every other update of a company has to leave the limit alone, or saving a
  # logo would silently exempt the customer from billing.
  test "an update that does not submit the field leaves the limit untouched" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)

    @company.update!(display_name: "Renamed")

    assert_equal 4, limit_row&.max_sessions
  end

  # A downgrade below the reservations has to go through, but it starves every
  # project without one, so whoever made it is told on the spot.
  test "lowering a limit below the project reservations saves it and warns" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 8)
    SessionConcurrencyLimit.set!(scope: reserved_project, max_sessions: 8)

    patch admin_company_path(@company), params: {
      company: { name: @company.name, email_domain: @company.email_domain, session_concurrency_limit: "4" }
    }

    assert_redirected_to admin_company_path(@company)
    assert_equal 4, limit_row.max_sessions
    assert_equal "Its projects reserve 8 sessions, more than its limit of 4: the reservations are paused, " \
                 "and every project shares the 4 until they are lowered to fit.", flash[:alert]
  end

  test "a limit that still covers the project reservations saves without a warning" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 8)
    SessionConcurrencyLimit.set!(scope: reserved_project, max_sessions: 4)

    patch admin_company_path(@company), params: {
      company: { name: @company.name, email_domain: @company.email_domain, session_concurrency_limit: "5" }
    }

    assert_equal 5, limit_row.max_sessions
    assert_nil flash[:alert]
  end
end
