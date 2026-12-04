# frozen_string_literal: true

require "test_helper"

class AzureRoleTest < ActiveSupport::TestCase
  test "a role names an Entra identity by its GUIDs and a lifetime between 15 minutes and an hour" do
    role = build(:azure_role, subscription_id: "9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d")
    assert role.valid?, role.errors.full_messages.to_sentence

    { name: "Ops Agent", kind: "service_principal", tenant_id: "contoso.onmicrosoft.com", client_id: "abc",
      subscription_id: "prod", token_lifetime_seconds: 7200 }.each do |attribute, value|
      invalid = build(:azure_role, attribute => value)
      assert_not invalid.valid?, "#{attribute}=#{value.inspect} should be refused"
      assert invalid.errors[attribute].any?
    end
    assert build(:azure_role, kind: "managed_identity", subscription_id: nil).valid?
  end

  test "pasted IDs are stored trimmed and in lower case, and a blank subscription is none" do
    role = build(:azure_role, tenant_id: " 0B7C3A5E-1F2D-4C6B-9A8E-3D5F7E9A1B2C ", subscription_id: " ")

    assert role.valid?, role.errors.full_messages.to_sentence
    assert_equal "0b7c3a5e-1f2d-4c6b-9a8e-3d5f7e9a1b2c", role.tenant_id
    assert_nil role.subscription_id
  end

  test "the subject is the role's own, and the audience is the one Entra suggests" do
    role = create(:azure_role)

    assert_equal "azure-role:#{role.id}", role.subject
    assert_equal "api://AzureADTokenExchange", AzureRole::AUDIENCE
  end

  test "names are unique within an integration" do
    role = create(:azure_role, name: "ops")

    assert_not build(:azure_role, integration: role.integration, name: "ops").valid?
    assert build(:azure_role, name: "ops").valid?
  end

  test "a role belongs only to a Cloud access integration, the one that also holds the AWS and Google roles" do
    github = create(:integration, :github)
    google_role = create(:google_role)

    assert_not build(:azure_role, integration: github).valid?
    assert build(:azure_role, integration: google_role.integration).valid?
  end

  test "for_project finds the roles of that project's integration only" do
    role = create(:azure_role)
    other = create(:azure_role)

    assert_equal [ role ], AzureRole.for_project(role.project).to_a
    assert_not_includes AzureRole.for_project(role.project), other
  end
end

class AzureCredentialIssuanceTest < ActiveSupport::TestCase
  test "the credential is stored encrypted, read back for redaction, and the row cannot be changed" do
    world = azure_step_session
    issuance = AzureCredentialIssuance.create!(
      azure_role: world[:role], project: world[:project], terminal_session: world[:session], role_name: "ops",
      tenant_id: world[:role].tenant_id, client_id: world[:role].client_id, resource: "https://graph.microsoft.com",
      subject: world[:role].subject, jti: "j1", credential: "eyJ.secret", expires_at: 1.hour.from_now
    )

    assert_not_includes issuance.encrypted_credential, "eyJ.secret"
    assert_equal "eyJ.secret", issuance.reload.credential
    assert_not issuance.assertion?
    assert_equal [ "eyJ.secret" ], AzureCredentialIssuance.secret_values_for(world[:session])
    assert_raises(ActiveRecord::ReadOnlyRecord) { issuance.update!(role_name: "other") }
  end
end

class IntegrationAzureTest < ActiveSupport::TestCase
  test "removing the integration removes its roles and their attachments" do
    role = create(:azure_role)
    workflow = create(:workflow, scope: role.project)
    step = create(:step, workflow: workflow, azure_role_ids: [ role.id ])

    role.integration.destroy!

    assert_not AzureRole.exists?(role.id)
    assert_empty step.reload.azure_role_ids
  end
end
