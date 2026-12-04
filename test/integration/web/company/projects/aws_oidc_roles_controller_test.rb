# frozen_string_literal: true

require "test_helper"

# Web::Company::Projects::AwsOidcRolesController with its policy: a role is an AWS account
# trusting the project, so managing roles is the project owner's or a company admin's, like
# connecting Cloud access itself.
class Web::Company::Projects::AwsOidcRolesControllerTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
  end

  teardown { teardown_authz }

  ROLE_PARAMS = { aws_oidc_role: { name: "prod-diag", role_arn: "arn:aws:iam::123456789012:role/diag",
                                   region: "eu-west-1", session_duration_seconds: 3600 } }.freeze

  test "managing roles is the project owner's or a company admin's" do
    connect!
    expectations = { owner: :allowed_write, admin: :allowed_write, collaborator: :denied, viewer: :denied,
                     stranger: :not_found, foreign_admin: :not_found }
    assert_role_matrix(expectations, transport: :web) do
      AwsOidcRole.where(name: "prod-diag").delete_all
      post company_project_cloud_access_aws_roles_path(@project), params: ROLE_PARAMS
    end
  end

  test "roles are added, edited and removed; an invalid ARN comes back against its field" do
    sign_in_as(@admin)
    connect!

    post company_project_cloud_access_aws_roles_path(@project), params: ROLE_PARAMS
    role = AwsOidcRole.find_by!(name: "prod-diag")
    assert_equal @admin, role.created_by

    patch company_project_cloud_access_aws_role_path(@project, role), params: { aws_oidc_role: { region: "us-east-1" } }
    assert_equal "us-east-1", role.reload.region

    patch company_project_cloud_access_aws_role_path(@project, role), params: { aws_oidc_role: { role_arn: "nope" } }
    assert_redirected_to company_project_integrations_path(@project)
    assert_match(/IAM role ARN/, Array(session["inertia_errors"][:role_arn]).to_sentence)

    delete company_project_cloud_access_aws_role_path(@project, role)
    assert_not AwsOidcRole.exists?(role.id)
  end

  test "verify reports the assumed role, or what AWS refused" do
    sign_in_as(@admin)
    role = create(:aws_oidc_role, integration: connect!)
    sts = FakeAwsOidcStsClient.new(region: role.region)
    AwsOidc::StsClient.stubs(:new).returns(sts)

    post verify_company_project_cloud_access_aws_role_path(@project, role)
    result = JSON.parse(response.body)
    assert result["ok"]
    assert_match(%r{assumed-role/flow-diagnostics/flow-verify-#{role.id}}, result["assumed_role_arn"])
    assert_equal "verify:integration:#{role.integration_id}",
                 JWT.decode(sts.calls.first.last[:token], nil, false).first["sub"]

    sts.raise_on = { assume_role_with_web_identity: AwsOidc::TrustPolicyError.new("not authorized") }
    post verify_company_project_cloud_access_aws_role_path(@project, role)
    result = JSON.parse(response.body)
    assert_not result["ok"]
    assert_equal "trust_policy", result["failure"]
    assert_match(/sts:TagSession/, result["message"])
  end

  private

  def connect!
    Integration.find_by(project: @project, provider: "cloud_access") ||
      create(:integration, :cloud_access, company: @company, project: @project)
  end
end
