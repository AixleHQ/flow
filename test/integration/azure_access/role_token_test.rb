# frozen_string_literal: true

require "test_helper"

# `aixle-azure-token --role <name>` posts here with the role, and the resource unless it wants the
# assertion itself, in headers; the body is what the helper prints, and on failure what the role's
# owner must change.
class AzureAccess::RoleTokenTest < ActionDispatch::IntegrationTest
  PATH = "/cloud/aws/credentials"

  setup do
    @world = azure_step_session
    @entra = stub_entra_client!
    stub_container_runtime
  end

  test "with a resource the answer is the access token document" do
    post PATH, headers: headers(role: "ops", resource: "arm")

    assert_response :ok
    assert_equal "application/json", response.media_type
    doc = JSON.parse(response.body)
    assert_equal FakeEntraClient::PRINCIPAL_ID, JWT.decode(doc["access_token"], nil, false).first["oid"]
    assert_equal "https://management.azure.com", doc["resource"]
  end

  test "without one the answer is the assertion and the IDs the SDKs need" do
    post PATH, headers: headers(role: "ops")

    assert_response :ok
    doc = JSON.parse(response.body)
    assert_equal "azure-role:#{@world[:role].id}", JWT.decode(doc["assertion"], nil, false).first["sub"]
    assert_equal @world[:role].client_id, doc["client_id"]
    assert_empty @entra.calls
  end

  test "a role the step does not have is forbidden, and says so" do
    post PATH, headers: headers(role: "someone-elses")

    assert_response :forbidden
    body = JSON.parse(response.body)
    assert_equal "not_entitled", body["error"]
    assert_match(/"someone-elses" is not attached to this step/, body["message"])
  end

  test "a resource that is not one is unprocessable, and lists the ones that are" do
    post PATH, headers: headers(role: "ops", resource: "ftp://x")

    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal "azure_resource", body["error"]
    assert_includes body["message"], "arm, graph, storage, keyvault"
  end

  test "a refused federated credential is a bad gateway naming the subject to trust" do
    @entra.raise_on = { token: AzureAccess::TrustError.new("AADSTS700213: no match", entra_code: "700213") }

    post PATH, headers: headers(role: "ops", resource: "arm")

    assert_response :bad_gateway
    body = JSON.parse(response.body)
    assert_equal "azure_trust", body["error"]
    assert_includes body["message"], "subject azure-role:#{@world[:role].id}"
  end

  test "the session key is still required" do
    post PATH, headers: headers(role: "ops").merge("X-Cloud-Key" => "wrong")

    assert_response :unauthorized
    assert_equal 0, AzureCredentialIssuance.count
  end

  private

  def headers(role:, resource: nil)
    session = @world[:session]
    { "X-Session-Id" => session.id.to_s, "X-Cloud-Key" => CloudAuth::SessionKey.generate(session),
      CloudCredentialsController::AZURE_ROLE_HEADER => role,
      CloudCredentialsController::AZURE_RESOURCE_HEADER => resource }.compact
  end
end
