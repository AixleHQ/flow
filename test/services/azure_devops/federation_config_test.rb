# frozen_string_literal: true

require "test_helper"

module AzureDevops
  class FederationConfigTest < ActiveSupport::TestCase
    test "is offered on an https deployment Azure can reach, as an issuer under /oidc on its own host" do
      with_azure_devops_federation_only

      assert_predicate FederationConfig, :enabled?
      assert_equal "https://flow.example.com/oidc/azure-devops", FederationConfig.issuer_url
    end

    # Entra fetches the discovery document and the keys itself, from the internet.
    test "is not offered on a deployment Entra can never read" do
      with_azure_devops_federation_only

      [ %w[http flow.example.com], %w[https localhost:3000], %w[https 10.0.0.5],
        %w[https flow.internal] ].each do |protocol, domain|
        Settings.stubs(:protocol).returns(protocol)
        Settings.stubs(:domain).returns(domain)

        assert_not FederationConfig.enabled?, "#{protocol}://#{domain} must not be offered"
      end
    end

    test "the test environment itself is not an issuer" do
      with_azure_devops_enabled

      assert_not FederationConfig.enabled?
    end

    test "the audience is Entra's token-exchange audience unless a sovereign cloud sets another" do
      with_azure_devops_federation_only
      assert_equal "api://AzureADTokenExchange", FederationConfig.audience

      Settings.azure_devops.federation = { audience: "api://AzureADTokenExchangeUSGov" }
      assert_equal "api://AzureADTokenExchangeUSGov", FederationConfig.audience
    end

    test "discovery names the issuer and the key set every Flow issuer shares" do
      with_azure_devops_federation_only

      document = FederationConfig.discovery

      assert_equal "https://flow.example.com/oidc/azure-devops", document[:issuer]
      assert_equal "https://flow.example.com/oidc/azure-devops/jwks", document[:jwks_uri]
      assert_equal [ "RS256" ], document[:id_token_signing_alg_values_supported]
    end
  end
end
