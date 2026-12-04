# frozen_string_literal: true

require "test_helper"

class GoogleRoleTest < ActiveSupport::TestCase
  test "a role names a provider, a service account, Google scopes and a lifetime Google accepts" do
    role = build(:google_role)
    assert role.valid?, role.errors.full_messages.to_sentence
    assert_equal "123456789", role.gcp_project_number
    assert_equal "flow-p7", role.pool_id

    { name: "Reports Agent", workload_identity_provider: "projects/x/providers/flow",
      service_account_email: "someone@gmail.com", scopes: [ "https://example.com/auth/drive" ],
      token_lifetime_seconds: 7200 }.each do |attribute, value|
      invalid = build(:google_role, attribute => value)
      assert_not invalid.valid?, "#{attribute}=#{value.inspect} should be refused"
      assert invalid.errors[attribute].any?
    end
    assert_not build(:google_role, scopes: []).valid?
  end

  test "the forms people paste are stored in one form" do
    role = build(:google_role,
                 workload_identity_provider: " //iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/flow-p7/providers/flow ",
                 service_account_email: "Reports-Agent@Acme-Flow.iam.gserviceaccount.com",
                 scopes: [ "drive", "https://www.googleapis.com/auth/drive", " spreadsheets " ])

    assert role.valid?, role.errors.full_messages.to_sentence
    assert_equal "projects/1/locations/global/workloadIdentityPools/flow-p7/providers/flow",
                 role.workload_identity_provider
    assert_equal "reports-agent@acme-flow.iam.gserviceaccount.com", role.service_account_email
    assert_equal %w[https://www.googleapis.com/auth/drive https://www.googleapis.com/auth/spreadsheets], role.scopes
  end

  test "the audience is the provider's default, and the members name the role's pool" do
    role = build(:google_role)
    pool = "iam.googleapis.com/projects/123456789/locations/global/workloadIdentityPools/flow-p7"

    assert_equal "https://iam.googleapis.com/#{role.workload_identity_provider}", role.audience
    assert_equal "principal://#{pool}/subject/verify:integration:7", role.principal("verify:integration:7")
    assert_equal "principalSet://#{pool}/attribute.kind/workflow", role.principal_set("kind", "workflow")
  end

  test "names are unique within an integration" do
    role = create(:google_role, name: "reports")

    assert_not build(:google_role, integration: role.integration, name: "reports").valid?
    assert build(:google_role, name: "reports").valid?
  end

  test "a role belongs only to a Google integration" do
    aws = create(:integration, :aws_oidc)

    assert_not build(:google_role, integration: aws).valid?
  end

  test "for_project finds the roles of that project's integration only" do
    role = create(:google_role)
    other = create(:google_role)

    assert_equal [ role ], GoogleRole.for_project(role.project).to_a
    assert_not_includes GoogleRole.for_project(role.project), other
  end
end

class IntegrationGoogleTest < ActiveSupport::TestCase
  test "a Google integration gets its own issuer key, is per project, and one per project" do
    integration = create(:integration, :google)

    assert_match(/\A[A-Za-z0-9]{32}\z/, integration.oidc_issuer_key)
    assert_not build(:integration, provider: :google, company: integration.company, project: nil).valid?
    assert_not build(:integration, provider: :google, company: integration.company, project: integration.project).valid?
  end

  test "removing the integration removes its roles and their attachments" do
    role = create(:google_role)
    workflow = create(:workflow, scope: role.project)
    step = create(:step, workflow: workflow, google_role_ids: [ role.id ])

    role.integration.destroy!

    assert_not GoogleRole.exists?(role.id)
    assert_empty step.reload.google_role_ids
  end
end
