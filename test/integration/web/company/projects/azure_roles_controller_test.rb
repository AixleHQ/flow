# frozen_string_literal: true

require "test_helper"

# Web::Company::Projects::AzureRolesController with its policy: a role is an Entra identity
# trusting the project, so managing roles is the project owner's or a company admin's, like
# connecting Cloud access itself.
class Web::Company::Projects::AzureRolesControllerTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
  end

  teardown { teardown_authz }

  ROLE_PARAMS = {
    azure_role: { name: "ops", kind: "app_registration", tenant_id: "0B7C3A5E-1F2D-4C6B-9A8E-3D5F7E9A1B2C",
                  client_id: "6f1e2d3c-4b5a-4968-8776-5a4b3c2d1e0f", subscription_id: "",
                  token_lifetime_seconds: 3600, allow_drafts: false }
  }.freeze

  test "managing roles is the project owner's or a company admin's" do
    connect!
    expectations = { owner: :allowed_write, admin: :allowed_write, collaborator: :denied, viewer: :denied,
                     stranger: :not_found, foreign_admin: :not_found }
    assert_role_matrix(expectations, transport: :web) do
      AzureRole.where(name: "ops").delete_all
      post company_project_cloud_access_azure_roles_path(@project), params: ROLE_PARAMS
    end
  end

  test "roles are added, edited and removed; an invalid ID comes back against its field" do
    sign_in_as(@admin)
    connect!

    post company_project_cloud_access_azure_roles_path(@project), params: ROLE_PARAMS
    role = AzureRole.find_by!(name: "ops")
    assert_equal @admin, role.created_by
    assert_equal "0b7c3a5e-1f2d-4c6b-9a8e-3d5f7e9a1b2c", role.tenant_id
    assert_nil role.subscription_id

    patch company_project_cloud_access_azure_role_path(@project, role),
          params: { azure_role: { allow_drafts: true, token_lifetime_seconds: 900 } }
    assert role.reload.allow_drafts
    assert_equal 900, role.token_lifetime_seconds

    patch company_project_cloud_access_azure_role_path(@project, role), params: { azure_role: { client_id: "my-app" } }
    assert_redirected_to company_project_integrations_path(@project)
    assert_match(/client\) ID/, Array(session["inertia_errors"][:client_id]).to_sentence)

    delete company_project_cloud_access_azure_role_path(@project, role)
    assert_not AzureRole.exists?(role.id)
  end

  test "verify signs the role's own subject and lists the subscriptions, or says what Entra refused" do
    sign_in_as(@admin)
    role = create(:azure_role, integration: connect!)
    entra = stub_entra_client!
    entra.subscriptions_list = [ AzureAccess::EntraClient::Subscription.new(id: "9a8b", name: "Production") ]
    entra.assignments = { "9a8b" => [ AzureAccess::EntraClient::RoleAssignment.new(
      role: "Reader", scope: "/subscriptions/9a8b", actions: [ "*/read" ], data_actions: []
    ) ] }
    entra.graph_roles = %w[User.Read.All Organization.Read.All]

    post verify_company_project_cloud_access_azure_role_path(@project, role)
    result = JSON.parse(response.body)
    assert result["ok"]
    assert_equal [ { "id" => "9a8b", "name" => "Production" } ], result["subscriptions"]
    assert_equal "azure-role:#{role.id}", result["subject"]
    assert_equal [ { "role" => "Reader", "scope" => "/subscriptions/9a8b", "actions" => [ "*/read" ],
                     "data_actions" => [] } ], result["role_assignments"]
    assert_equal %w[Organization.Read.All User.Read.All], result["graph_permissions"]
    assert_equal FakeEntraClient::PRINCIPAL_ID, entra.calls.find { |name, _| name == :role_assignments }.last[:principal_id]
    (_, call), = entra.calls
    assert_equal "azure-role:#{role.id}", JWT.decode(call[:assertion], nil, false).first["sub"]
    assert_equal "https://management.azure.com/.default", call[:scope]

    entra.assignments = { "9a8b" => nil }
    post verify_company_project_cloud_access_azure_role_path(@project, role)
    assert_nil JSON.parse(response.body)["role_assignments"], "an identity that may not read them shows none"

    entra.raise_on = { token: AzureAccess::TrustError.new("AADSTS70025: no federated credential",
                                                          entra_code: "70025") }
    post verify_company_project_cloud_access_azure_role_path(@project, role)
    result = JSON.parse(response.body)
    assert_not result["ok"]
    assert_equal "trust", result["failure"]
    assert_includes result["message"], "has no federated credential"
    assert_includes result["message"], OidcIssuer.integration_url(role.integration)
  end

  private

  def connect!
    Integration.find_by(project: @project, provider: "cloud_access") ||
      create(:integration, :cloud_access, company: @company, project: @project)
  end
end
