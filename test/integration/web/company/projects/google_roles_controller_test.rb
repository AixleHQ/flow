# frozen_string_literal: true

require "test_helper"

# Web::Company::Projects::GoogleRolesController with its policy: a role is a Google Cloud
# service account trusting the project, so managing roles is the project owner's or a company
# admin's, like connecting Cloud access itself.
class Web::Company::Projects::GoogleRolesControllerTest < ActionDispatch::IntegrationTest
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

  test "managing roles is the project owner's or a company admin's" do
    connect!
    expectations = { owner: :allowed_write, admin: :allowed_write, collaborator: :denied, viewer: :denied,
                     stranger: :not_found, foreign_admin: :not_found }
    assert_role_matrix(expectations, transport: :web) do
      GoogleRole.where(name: "reports").delete_all
      post company_project_cloud_access_google_roles_path(@project), params: ROLE_PARAMS
    end
  end

  test "roles are added, edited and removed; an invalid account comes back against its field" do
    sign_in_as(@admin)
    connect!

    post company_project_cloud_access_google_roles_path(@project), params: ROLE_PARAMS
    role = GoogleRole.find_by!(name: "reports")
    assert_equal @admin, role.created_by
    assert_equal %w[https://www.googleapis.com/auth/spreadsheets https://www.googleapis.com/auth/drive.readonly],
                 role.scopes

    patch company_project_cloud_access_google_role_path(@project, role), params: { google_role: { token_lifetime_seconds: 900 } }
    assert_equal 900, role.reload.token_lifetime_seconds

    patch company_project_cloud_access_google_role_path(@project, role), params: { google_role: { service_account_email: "a@b.c" } }
    assert_redirected_to company_project_integrations_path(@project)
    assert_match(/service account email/, Array(session["inertia_errors"][:service_account_email]).to_sentence)

    delete company_project_cloud_access_google_role_path(@project, role)
    assert_not GoogleRole.exists?(role.id)
  end

  test "verify reports the account and scopes, or what Google refused and the member to grant" do
    sign_in_as(@admin)
    role = create(:google_role, integration: connect!)
    sts = stub_google_sts_client!

    post verify_company_project_cloud_access_google_role_path(@project, role)
    result = JSON.parse(response.body)
    assert result["ok"]
    assert_equal role.service_account_email, result["account_email"]
    assert_equal role.scopes, result["scopes"]
    assert_equal "verify:integration:#{role.integration_id}",
                 JWT.decode(sts.calls.first.last[:subject_token], nil, false).first["sub"]
    assert_includes sts.calls.second.last[:scopes], GoogleAccess::Verifier::EMAIL_SCOPE

    sts.raise_on = { service_account_token: GoogleAccess::TrustError.new("Permission denied") }
    post verify_company_project_cloud_access_google_role_path(@project, role)
    result = JSON.parse(response.body)
    assert_not result["ok"]
    assert_equal "trust", result["failure"]
    assert_equal role.principal("verify:integration:#{role.integration_id}"), result["member"]
    assert_includes result["message"], result["member"]
  end

  private

  def connect!
    Integration.find_by(project: @project, provider: "cloud_access") ||
      create(:integration, :cloud_access, company: @company, project: @project)
  end
end
