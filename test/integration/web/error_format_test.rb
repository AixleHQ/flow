# frozen_string_literal: true

require "test_helper"

# The JSON refusals outside /api/v1 have the same `code` and `message` as those inside it.
class Web::ErrorFormatTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
  end

  test "a passkey sign-in with no challenge" do
    post passkey_login_path, params: { credential: { id: "x" } }, as: :json

    assert_refusal :unprocessable_entity, "no_challenge"
  end

  test "a passkey registration with no challenge" do
    sign_in_as(@user)

    post passkeys_path, params: { credential: { id: "x" } }, as: :json

    assert_refusal :unprocessable_entity, "no_challenge"
  end

  test "enrolling one-time codes twice" do
    sign_in_as(@user)
    post totp_path
    post confirm_totp_path, params: { code: ROTP::TOTP.new(response.parsed_body["secret"]).now }

    post totp_path

    assert_refusal :conflict, "already_enabled"
  end

  test "a consent change that names no switch" do
    sign_in_as(@user)

    patch profile_connection_act_as_consent_path("github", @project.id), params: {}, as: :json

    assert_refusal :unprocessable_entity, "invalid_parameter"
  end

  test "a YouTrack connection without a usable URL" do
    sign_in_as(@user)

    post youtrack_connect_company_project_integrations_path(@project), params: { instance_url: "nope" }, as: :json

    assert_refusal :unprocessable_content, "validation_failed"
  end

  test "a container's credential request without a valid session" do
    %w[/agents/credentials /agents/git/credentials /azure/git/credentials /cloud/aws/credentials].each do |path|
      post path, as: :json

      assert_refusal :unauthorized, "unauthenticated"
    end
  end

  test "a consent change for a project out of reach" do
    sign_in_as(@user)
    other_company = create(:company)
    foreign = create(:project, company: other_company, owner: create(:user, :admin, company: other_company))

    patch profile_connection_act_as_consent_path("github", foreign.id), params: { in_own_tasks: true }, as: :json

    assert_refusal :not_found, "not_found"
  end

  test "a consent change for an unknown provider" do
    sign_in_as(@user)

    patch profile_connection_act_as_consent_path("azure_devops", @project.id), params: { in_own_tasks: true }, as: :json

    assert_refusal :not_found, "not_found"
  end

  test "the webhook of a Jira connection made with OAuth" do
    sign_in_as(@user)
    integration = create(:integration, :jira_oauth, :active, project: @project, company: @company)

    get jira_webhook_company_project_integration_path(@project, integration), as: :json

    assert_refusal :not_found, "not_service_account"
  end

  test "finishing a product tour that does not exist" do
    sign_in_as(@user)

    with_feature(:product_tour, true) do
      patch company_product_tour_path(company_slug: @company.slug), params: { variant: "x" }, as: :json
    end

    assert_refusal :unprocessable_content, "invalid_parameter"
  end

  test "the platform dashboard's days that do not parse or run backwards" do
    sign_in_as(create(:user, :dashboard_viewer, company: @company, password: AuthHelper::TEST_PASSWORD))
    backwards = { from: "2026-10-31", to: "2026-10-01", format: :json }

    [
      waits_dashboard_path(from: "October", to: "2026-10-31", format: :json),
      waits_dashboard_path(**backwards),
      dashboard_company_path(@company, **backwards),
      hours_dashboard_company_path(@company, **backwards, day: "2026-10-14")
    ].each do |path|
      get path

      assert_refusal :bad_request, "invalid_date_range"
    end
  end

  test "the admin dashboard's days that run backwards" do
    sign_in_as(create(:user, :super_admin, :onboarding_completed, company: @company,
                                                                  password: AuthHelper::TEST_PASSWORD))

    get waits_admin_dashboard_path(from: "2026-10-31", to: "2026-10-01", format: :json)

    assert_refusal :bad_request, "invalid_date_range"
  end

  test "the agency dashboard's days and clients it cannot show" do
    enable_agencies!
    agency = create(:agency)
    client = create(:company)
    AgencyAttachment.start!(agency: agency, company: client, source: "operator")
    sign_in_as(create(:agency_membership, :admin, :all_clients, agency: agency,
                                                                user: create(:user, password: AuthHelper::TEST_PASSWORD)).user)
    scope = { agency_slug: agency.slug, format: :json }
    before_attachment = scope.merge(from: "2000-01-01", to: "2000-01-31")
    not_a_client = scope.merge(id: @company.id, from: "2026-10-01", to: "2026-10-31")

    [
      agency_dashboard_waits_path(**scope, from: "2026-10-31", to: "2026-10-01"),
      agency_dashboard_waits_path(**scope, from: "October", to: "2026-10-31"),
      agency_dashboard_company_path(**before_attachment, id: client.id),
      agency_dashboard_company_hours_path(**before_attachment, id: client.id, day: "2000-01-01"),
      agency_dashboard_company_hours_path(**scope, id: client.id, from: "2000-01-01",
                                          to: Time.current.utc.to_date.iso8601, day: "2000-01-01")
    ].each do |path|
      get path

      assert_refusal :bad_request, "invalid_date_range"
    end

    [
      agency_dashboard_company_path(**not_a_client),
      agency_dashboard_company_hours_path(**not_a_client, day: "2026-10-14")
    ].each do |path|
      get path

      assert_refusal :not_found, "not_found"
    end
  end

  private

  def assert_refusal(status, code)
    assert_response status
    body = response.parsed_body
    assert_equal code, body["code"]
    assert_predicate body["message"], :present?
    assert_empty body.keys - %w[code message details]
  end
end
