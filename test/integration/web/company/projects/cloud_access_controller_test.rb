# frozen_string_literal: true

require "test_helper"

# Web::Company::Projects::CloudAccessController with its policy, and the part of the
# integrations page the Cloud access dialog reads: connecting decides which clouds may trust
# the project, so it is the project owner's or a company admin's.
class Web::Company::Projects::CloudAccessControllerTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
  end

  teardown { teardown_authz }

  test "connecting is the project owner's or a company admin's" do
    expectations = { owner: :allowed_write, admin: :allowed_write, collaborator: :denied, viewer: :denied,
                     stranger: :not_found, foreign_admin: :not_found }
    assert_role_matrix(expectations, transport: :web) do
      post connect_company_project_cloud_access_path(@project)
    end

    integration = Integration.find_by!(project: @project, provider: "cloud_access")
    assert integration.active?
    assert_equal "Cloud access (OIDC)", integration.name
    assert_match(/\A[A-Za-z0-9]{32}\z/, integration.oidc_issuer_key)
  end

  test "disconnecting keeps the issuer and every cloud's roles, and connecting again revives them" do
    sign_in_as(@admin)
    integration = create(:integration, :cloud_access, company: @company, project: @project)
    aws_role = create(:aws_oidc_role, integration: integration)
    google_role = create(:google_role, integration: integration)
    azure_role = create(:azure_role, integration: integration)
    key = integration.oidc_issuer_key

    delete disconnect_company_project_cloud_access_path(@project)
    assert_equal "inactive", integration.reload.status

    post connect_company_project_cloud_access_path(@project)
    assert_equal "active", integration.reload.status
    assert_equal key, integration.oidc_issuer_key
    assert AwsOidcRole.exists?(aws_role.id)
    assert GoogleRole.exists?(google_role.id)
    assert AzureRole.exists?(azure_role.id)
  end

  test "the integrations page carries one issuer, each cloud's setup and roles, and no secret" do
    sign_in_as(@admin)
    integration = create(:integration, :cloud_access, company: @company, project: @project)
    aws_role = create(:aws_oidc_role, integration: integration)
    google_role = create(:google_role, integration: integration)
    azure_role = create(:azure_role, integration: integration, name: "ops")

    Bullet.enable = false
    get company_project_integrations_path(@project)

    props = inertia.props[:cloudAccess]
    assert props[:canManage]
    connection = props[:connection]
    issuer = OidcIssuer.integration_url(integration)
    assert_equal issuer, connection[:issuerUrl]

    aws = connection[:aws]
    assert_equal issuer, aws[:issuerUrl]
    assert_equal [ aws_role.name ], aws[:roles].map { |r| r[:name] }
    assert_equal "123456789012", aws[:roles].first[:accountId]

    google = connection[:google]
    assert_equal issuer, google[:issuerUrl]
    assert_equal GoogleAccess::Token::ATTRIBUTE_MAPPING, google[:attributeMapping]
    assert_equal [ google_role.name ], google[:roles].map { |r| r[:name] }
    assert_equal google_role.service_account_email, google[:roles].first[:accountEmail]

    azure = connection[:azure]
    assert_equal issuer, azure[:issuerUrl]
    assert_equal "api://AzureADTokenExchange", azure[:audience]
    assert_equal [ [ "ops", azure_role.client_id, "azure-role:#{azure_role.id}" ] ],
                 azure[:roles].map { |r| [ r[:name], r[:clientId], r[:subject] ] }

    assert_no_match(/private|secret/i, connection.to_json)
  ensure
    Bullet.enable = true
  end

  test "a project without Cloud access shows the Connect entries to those who may connect" do
    sign_in_as(@admin)

    get company_project_integrations_path(@project)

    props = inertia.props[:cloudAccess]
    assert props[:canManage]
    assert_nil props[:connection]
  end
end
