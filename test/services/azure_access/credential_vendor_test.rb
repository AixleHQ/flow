# frozen_string_literal: true

require "test_helper"

module AzureAccess
  class CredentialVendorTest < ActiveSupport::TestCase
    setup do
      @world = azure_step_session(subscription_id: "9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d")
      @entra = stub_entra_client!
      @runtime = stub_container_runtime
    end

    test "with a resource, Rails exchanges an assertion naming the role and hands back only the access token" do
      issuance = vendor(resource: "graph").call

      (_, call), = @entra.calls
      assert_equal @world[:role].tenant_id, call[:tenant_id]
      assert_equal @world[:role].client_id, call[:client_id]
      assert_equal "https://graph.microsoft.com/.default", call[:scope]

      payload = JWT.decode(call[:assertion], nil, false).first
      assert_equal "azure-role:#{@world[:role].id}", payload["sub"]
      assert_equal OidcIssuer.integration_url(@world[:integration]), payload["iss"]
      assert_equal "api://AzureADTokenExchange", payload["aud"]
      assert_equal "workflow", payload["flow_kind"]
      assert_equal @world[:workflow].id.to_s, payload["flow_workflow"]
      assert_operator payload["exp"] - payload["iat"], :<=, 300

      assert_equal "https://graph.microsoft.com", issuance.resource
      assert_equal payload["jti"], issuance.jti
      assert_equal @world[:user], issuance.user
      assert_equal @world[:session].step_run, issuance.step_run

      doc = JSON.parse(vendor(resource: "graph").to_response_json)
      assert_equal issuance.credential, doc["access_token"]
      assert_equal "Bearer", doc["token_type"]
      assert_includes 3590..3599, doc["expires_in"]
    end

    test "without a resource the signed assertion itself is handed out, for the role's lifetime, with the IDs" do
      @world[:role].update!(token_lifetime_seconds: 1800)

      doc = JSON.parse(vendor.to_response_json)

      assert_empty @entra.calls
      payload = JWT.decode(doc["assertion"], nil, false).first
      assert_equal "azure-role:#{@world[:role].id}", payload["sub"]
      assert_equal 1800, payload["exp"] - payload["iat"]
      assert_equal @world[:role].tenant_id, doc["tenant_id"]
      assert_equal @world[:role].client_id, doc["client_id"]
      assert_equal @world[:role].subscription_id, doc["subscription_id"]
      assert AzureCredentialIssuance.last.assertion?
    end

    test "a credential is handed out again per resource until it is close to expiring" do
      first = vendor(resource: "arm").call

      assert_equal first, vendor(resource: "arm").call
      assert_not_equal first, vendor(resource: "graph").call
      assert_equal 2, @entra.calls.size

      travel_to(first.expires_at - CredentialVendor::REFRESH_SKEW + 1.second) do
        assert_not_equal first, vendor(resource: "arm").call
      end
      assert_equal 3, @entra.calls.size
    end

    test "the credential joins the session's redaction list before it leaves" do
      token = vendor(resource: "arm").call.credential
      assertion = vendor.call.credential
      list = @runtime.fs[Sessions::SecretRegistry::LIST_PATH].lines.map { |line| Base64.decode64(line.strip) }

      assert_includes Sessions::SecretRedactor.secret_values_for(@world[:session]), token
      assert_includes list, token
      assert_includes list, assertion
    end

    test "nothing is returned when log redaction cannot be armed" do
      @runtime.fail_write(Sessions::SecretRegistry::LIST_PATH)

      assert_raises(ProviderError) { vendor.call }
    end

    test "a role that is not attached to the step, or not known, is refused" do
      world = azure_step_session(attach: false)

      assert_raises(NotEntitledError) { CredentialVendor.new(session: world[:session], role_name: "ops").call }
      assert_raises(NotEntitledError) { CredentialVendor.new(session: @world[:session], role_name: "other").call }
      assert_empty @entra.calls
    end

    test "a session that is not a workflow step, or a disconnected integration, gets nothing" do
      @world[:integration].update!(status: "inactive")
      assert_raises(NotEntitledError) { vendor.call }

      @world[:integration].update!(status: "active")
      @world[:session].update!(session_type: "agent_session")
      assert_raises(NotEntitledError) { vendor.call }
    end

    test "a draft's test run is refused unless the role allows drafts, and is then named as a draft" do
      draft = create(:workflow, scope: @world[:project], draft_of: @world[:workflow])
      @world[:step].update!(workflow: draft)

      error = assert_raises(NotEntitledError) { vendor.call }
      assert_includes error.message, "Allow draft test runs"

      @world[:role].update!(allow_drafts: true)
      payload = JWT.decode(vendor.call.credential, nil, false).first
      assert_equal "draft", payload["flow_kind"]
      assert_equal "azure-role:#{@world[:role].id}", payload["sub"]
    end

    test "a role attached to the workflow's base list reaches every step" do
      @world[:step].update!(azure_role_ids: [])
      @world[:workflow].update!(config: @world[:workflow].config.merge("base_azure_role_ids" => [ @world[:role].id ]))

      assert_equal @world[:role], vendor.call.azure_role
    end

    test "a refused federated credential says what to add, and nothing is recorded" do
      @entra.raise_on = { token: TrustError.new("AADSTS70021: No matching federated identity record found.",
                                                entra_code: "70021") }

      error = assert_raises(TrustError) { vendor(resource: "arm").call }

      assert_equal "70021", error.entra_code
      assert_includes error.message, "subject azure-role:#{@world[:role].id}"
      assert_includes error.message, OidcIssuer.integration_url(@world[:integration])
      assert_includes error.message, "Entra said: AADSTS70021"
      assert_equal 0, AzureCredentialIssuance.count
    end

    test "an unknown resource is refused before anything is signed" do
      assert_raises(ResourceError) { vendor(resource: "ftp://example.com") }
      assert_equal %w[https://management.azure.com https://vault.azure.net https://example.com/api],
                   [ Resources.resolve(nil), Resources.resolve("KeyVault"), Resources.resolve("https://example.com/api/.default") ]
    end

    private

    def vendor(resource: nil)
      CredentialVendor.new(session: @world[:session], role_name: "ops", resource: resource)
    end
  end
end
