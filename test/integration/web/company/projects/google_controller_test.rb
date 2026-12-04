# frozen_string_literal: true

require "test_helper"

# Web::Company::Projects::GoogleController and GoogleRolesController with their policies:
# connecting decides which Google projects may trust the project, so it and its roles are
# the project owner's or a company admin's.
class Web::Company::Projects::GoogleControllerTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
  end

  teardown { teardown_authz }

  ROLE_PARAMS = {
    google_role: { name: "reports", service_account_email: "reports-agent@acme-flow.iam.gserviceaccount.com",
                   workload_identity_provider: "projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow",
                   scopes: %w[spreadsheets drive.readonly], token_lifetime_seconds: 3600 }
  }.freeze

  test "connecting is the project owner's or a company admin's" do
    expectations = { owner: :allowed_write, admin: :allowed_write, collaborator: :denied, viewer: :denied,
                     stranger: :not_found, foreign_admin: :not_found }
    assert_role_matrix(expectations, transport: :web) do
      post connect_company_project_google_path(@project)
    end

    integration = Integration.find_by!(project: @project, provider: "google")
    assert integration.active?
    assert_equal "Google Workspace & Cloud", integration.name
    assert_match(/\A[A-Za-z0-9]{32}\z/, integration.oidc_issuer_key)
  end

  test "managing roles follows the same rule" do
    connect!
    expectations = { owner: :allowed_write, admin: :allowed_write, collaborator: :denied, viewer: :denied,
                     stranger: :not_found, foreign_admin: :not_found }
    assert_role_matrix(expectations, transport: :web) do
      GoogleRole.where(name: "reports").delete_all
      post company_project_google_roles_path(@project), params: ROLE_PARAMS
    end
  end

  test "disconnecting keeps the issuer and the roles, and connecting again revives them" do
    sign_in_as(@admin)
    integration = connect!
    role = create(:google_role, integration: integration)
    key = integration.oidc_issuer_key

    delete disconnect_company_project_google_path(@project)
    assert_equal "inactive", integration.reload.status

    post connect_company_project_google_path(@project)
    assert_equal "active", integration.reload.status
    assert_equal key, integration.oidc_issuer_key
    assert GoogleRole.exists?(role.id)
  end

  test "roles are added, edited and removed; an invalid account comes back against its field" do
    sign_in_as(@admin)
    connect!

    post company_project_google_roles_path(@project), params: ROLE_PARAMS
    role = GoogleRole.find_by!(name: "reports")
    assert_equal @admin, role.created_by
    assert_equal %w[https://www.googleapis.com/auth/spreadsheets https://www.googleapis.com/auth/drive.readonly],
                 role.scopes

    patch company_project_google_role_path(@project, role), params: { google_role: { token_lifetime_seconds: 900 } }
    assert_equal 900, role.reload.token_lifetime_seconds

    patch company_project_google_role_path(@project, role), params: { google_role: { service_account_email: "a@b.c" } }
    assert_redirected_to company_project_integrations_path(@project)
    assert_match(/service account email/, Array(session["inertia_errors"][:service_account_email]).to_sentence)

    delete company_project_google_role_path(@project, role)
    assert_not GoogleRole.exists?(role.id)
  end

  test "verify reports the account and scopes, or what Google refused and the member to grant" do
    sign_in_as(@admin)
    role = create(:google_role, integration: connect!)
    sts = stub_google_sts_client!

    post verify_company_project_google_role_path(@project, role)
    result = JSON.parse(response.body)
    assert result["ok"]
    assert_equal role.service_account_email, result["account_email"]
    assert_equal role.scopes, result["scopes"]
    assert_equal "verify:integration:#{role.integration_id}",
                 JWT.decode(sts.calls.first.last[:subject_token], nil, false).first["sub"]
    assert_includes sts.calls.second.last[:scopes], GoogleAccess::Verifier::EMAIL_SCOPE

    sts.raise_on = { service_account_token: GoogleAccess::TrustError.new("Permission denied") }
    post verify_company_project_google_role_path(@project, role)
    result = JSON.parse(response.body)
    assert_not result["ok"]
    assert_equal "trust", result["failure"]
    assert_equal role.principal("verify:integration:#{role.integration_id}"), result["member"]
    assert_includes result["message"], result["member"]
  end

  test "the integrations page carries what the dialog needs and no secret" do
    sign_in_as(@admin)
    role = create(:google_role, integration: connect!)

    Bullet.enable = false
    get company_project_integrations_path(@project)

    props = inertia.props[:google]
    assert props[:canManage]
    connection = props[:connection]
    assert_equal OidcIssuer.integration_url(role.integration), connection[:issuerUrl]
    assert_equal GoogleAccess::Token::ATTRIBUTE_MAPPING, connection[:attributeMapping]
    assert_equal [ role.name ], connection[:roles].map { |r| r[:name] }
    assert_equal role.service_account_email, connection[:roles].first[:accountEmail]
  ensure
    Bullet.enable = true
  end

  private

  def connect!
    Integration.find_by(project: @project, provider: "google") ||
      create(:integration, :google, company: @company, project: @project)
  end
end
