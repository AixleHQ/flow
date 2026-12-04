# frozen_string_literal: true

require "test_helper"

module AzureAccess
  # Pins FakeEntraClient to the real client's surface, and the real client to Entra's and ARM's
  # wire format through WebMock (docs/testing.md R4). Error bodies are the shapes Microsoft
  # documents for the client credentials grant. No test here reaches Microsoft.
  class EntraClientContractTest < ActiveSupport::TestCase
    TENANT = "0b7c3a5e-1f2d-4c6b-9a8e-3d5f7e9a1b2c"
    CLIENT = "6f1e2d3c-4b5a-4968-8776-5a4b3c2d1e0f"
    TOKEN_URL = "https://login.microsoftonline.com/#{TENANT}/oauth2/v2.0/token".freeze
    SEAM_METHODS = %i[token subscriptions role_assignments].freeze

    test "the fake implements every public method of the real client with the same parameters" do
      assert_equal SEAM_METHODS.sort, EntraClient.public_instance_methods(false).sort
      SEAM_METHODS.each do |name|
        assert_equal EntraClient.instance_method(name).parameters, FakeEntraClient.instance_method(name).parameters,
                     "#{name} differs"
      end
    end

    test "the fake returns the real client's value objects" do
      fake = FakeEntraClient.new
      fake.subscriptions_list = [ EntraClient::Subscription.new(id: "s", name: "n") ]

      assert_instance_of EntraClient::AccessToken, fake.token(tenant_id: TENANT, client_id: CLIENT, assertion: "a",
                                                              scope: "x/.default")
      assert_instance_of EntraClient::Subscription, fake.subscriptions("t").first
      fake.assignments = { "s" => [ EntraClient::RoleAssignment.new(role: "Reader", scope: "/subscriptions/s",
                                                                    actions: [ "*/read" ], data_actions: []) ] }
      assert_instance_of EntraClient::RoleAssignment,
                         fake.role_assignments("t", subscription_id: "s", principal_id: "p").first
    end

    test "the token request is a client credentials grant with Flow's JWT as the client assertion" do
      stub = stub_request(:post, TOKEN_URL)
             .with(body: { "grant_type" => "client_credentials", "client_id" => CLIENT,
                           "scope" => "https://management.azure.com/.default",
                           "client_assertion_type" => "urn:ietf:params:oauth:client-assertion-type:jwt-bearer",
                           "client_assertion" => "jwt" })
             .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                        body: { token_type: "Bearer", expires_in: 3599, ext_expires_in: 3599,
                                access_token: "eyJ0eXAi.arm" }.to_json)

      freeze_time do
        token = EntraClient.new.token(tenant_id: TENANT, client_id: CLIENT, assertion: "jwt",
                                      scope: "https://management.azure.com/.default")

        assert_requested stub
        assert_equal "eyJ0eXAi.arm", token.token
        assert_equal Time.current + 3599, token.expires_at
      end
    end

    {
      [ "invalid_request", "AADSTS70021: No matching federated identity record found for presented assertion. " \
                           "Assertion Issuer: 'https://flow.example/oidc/k'." ] => [ TrustError, "70021" ],
      [ "invalid_client", "AADSTS700213: No matching federated identity record found for presented assertion " \
                          "subject 'azure-role:7'." ] => [ TrustError, "700213" ],
      [ "unauthorized_client", "AADSTS700016: Application with identifier '6f1e2d3c' was not found in the " \
                               "directory 'Contoso'." ] => [ IdentityError, "700016" ],
      [ "invalid_resource", "AADSTS500011: The resource principal named https://nothing.example was not found " \
                            "in the tenant." ] => [ ResourceError, "500011" ],
      [ "temporarily_unavailable", "AADSTS50196: The server terminated an operation because it encountered a " \
                                   "client request loop." ] => [ ProviderError, "50196" ]
    }.each do |(code, description), (error_class, entra_code)|
      test "Entra #{code} \"#{description.truncate(40)}\" comes out as #{error_class.name.demodulize}" do
        stub_request(:post, TOKEN_URL)
          .to_return(status: 400, headers: { "Content-Type" => "application/json" },
                     body: { error: code, error_description: "#{description}\r\nTrace ID: 1\r\nCorrelation ID: 2",
                             error_codes: [ entra_code.to_i ] }.to_json)

        error = assert_raises(error_class) do
          EntraClient.new.token(tenant_id: TENANT, client_id: CLIENT, assertion: "jwt", scope: "x/.default")
        end
        assert_equal entra_code, error.entra_code
        assert_equal description, error.message
      end
    end

    test "Entra's trace footer is left out of the message, on its own line or on the same one" do
      stub_request(:post, TOKEN_URL)
        .to_return(status: 400, headers: { "Content-Type" => "application/json" },
                   body: { error: "invalid_client",
                           error_description: "AADSTS70025: The client has no configured federated identity " \
                                              "credentials. Trace ID: 1 Correlation ID: 2 Timestamp: 2026-12-04" }.to_json)

      error = assert_raises(TrustError) do
        EntraClient.new.token(tenant_id: TENANT, client_id: CLIENT, assertion: "jwt", scope: "x/.default")
      end
      assert_equal "AADSTS70025: The client has no configured federated identity credentials.", error.message
    end

    test "Entra failing on its side, or not answering, is the provider's error" do
      stub_request(:post, TOKEN_URL).to_return(status: 503, body: "")
      error = assert_raises(ProviderError) do
        EntraClient.new.token(tenant_id: TENANT, client_id: CLIENT, assertion: "jwt", scope: "x/.default")
      end
      assert_nil error.entra_code

      stub_request(:post, TOKEN_URL).to_timeout
      assert_raises(ProviderError) do
        EntraClient.new.token(tenant_id: TENANT, client_id: CLIENT, assertion: "jwt", scope: "x/.default")
      end
    end

    test "the subscription list is read with the ARM token" do
      stub_request(:get, EntraClient::ARM_SUBSCRIPTIONS_URL)
        .with(headers: { "Authorization" => "Bearer eyJ0eXAi.arm" })
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { id: "/subscriptions/9a8b", subscriptionId: "9a8b", displayName: "Production",
                                      state: "Enabled", tenantId: TENANT } ], count: { type: "Total", value: 1 } }.to_json)

      assert_equal [ EntraClient::Subscription.new(id: "9a8b", name: "Production") ],
                   EntraClient.new.subscriptions("eyJ0eXAi.arm")
    end

    test "role assignments come with the actions of each role, its definition read once" do
      reader = "/subscriptions/9a8b/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7"
      stub_request(:get, "https://management.azure.com/subscriptions/9a8b/providers/Microsoft.Authorization/roleAssignments")
        .with(query: { "api-version" => "2022-04-01", "$filter" => "assignedTo('p-1')" },
              headers: { "Authorization" => "Bearer eyJ0eXAi.arm" })
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { properties: { roleDefinitionId: reader, scope: "/subscriptions/9a8b",
                                                    principalId: "p-1" } },
                                    { properties: { roleDefinitionId: reader, scope: "/subscriptions/9a8b/resourceGroups/rg",
                                                    principalId: "p-1" } } ] }.to_json)
      definition = stub_request(:get, "https://management.azure.com#{reader}")
                   .with(query: { "api-version" => "2022-04-01" })
                   .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                              body: { properties: { roleName: "Reader", type: "BuiltInRole",
                                                    permissions: [ { actions: [ "*/read" ], notActions: [],
                                                                     dataActions: [], notDataActions: [] } ] } }.to_json)

      assignments = EntraClient.new.role_assignments("eyJ0eXAi.arm", subscription_id: "9a8b", principal_id: "p-1")

      assert_equal [ EntraClient::RoleAssignment.new(role: "Reader", scope: "/subscriptions/9a8b", actions: [ "*/read" ],
                                                     data_actions: []),
                     EntraClient::RoleAssignment.new(role: "Reader", scope: "/subscriptions/9a8b/resourceGroups/rg",
                                                     actions: [ "*/read" ], data_actions: []) ], assignments
      assert_requested definition, times: 1
    end

    test "an identity that may not read its role assignments gets none back, not an error" do
      stub_request(:get, %r{\Ahttps://management\.azure\.com/subscriptions/9a8b/providers/Microsoft\.Authorization/roleAssignments})
        .to_return(status: 403, headers: { "Content-Type" => "application/json" },
                   body: { error: { code: "AuthorizationFailed", message: "does not have authorization" } }.to_json)

      assert_nil EntraClient.new.role_assignments("t", subscription_id: "9a8b", principal_id: "p-1")
    end

    test "ARM refusing the token is the provider's error with ARM's message" do
      stub_request(:get, EntraClient::ARM_SUBSCRIPTIONS_URL)
        .to_return(status: 401, headers: { "Content-Type" => "application/json" },
                   body: { error: { code: "InvalidAuthenticationToken", message: "The access token is invalid." } }.to_json)

      error = assert_raises(ProviderError) { EntraClient.new.subscriptions("gone") }
      assert_includes error.message, "The access token is invalid."
    end
  end
end
