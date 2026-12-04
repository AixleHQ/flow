# frozen_string_literal: true

require "test_helper"

# Entra fetches these two documents anonymously, at the issuer the customer's
# federated credential names.
class AzureDevops::IssuerTest < ActionDispatch::IntegrationTest
  test "serves the discovery document at the issuer's own path, to anyone" do
    with_azure_devops_federation_only

    get "#{URI(AzureDevops::FederationConfig.issuer_url).path}/.well-known/openid-configuration"

    assert_response :success
    assert_equal AzureDevops::FederationConfig.issuer_url, response.parsed_body["issuer"]
    assert_match(/public/, response.headers["Cache-Control"])

    get URI(response.parsed_body["jwks_uri"]).path

    assert_response :success
    assert_equal OidcIssuer::SigningKeys.jwks[:keys].pluck("kid"), response.parsed_body["keys"].pluck("kid")
    assert response.parsed_body["keys"].none? { |jwk| (jwk.keys & %w[d p q dp dq qi]).any? }
  end

  test "a token Flow signs for the exchange verifies against what the issuer publishes" do
    with_azure_devops_federation_only
    company = create(:company)
    tenant = SecureRandom.uuid
    assertion = nil
    stub_request(:post, "#{AzureDevopsTestHelper::AZURE_TOKEN_HOST}/#{tenant}/oauth2/v2.0/token").to_return do |request|
      assertion = Rack::Utils.parse_query(request.body)["client_assertion"]
      { status: 200, headers: { "Content-Type" => "application/json" },
        body: { access_token: "t", expires_in: 3600 }.to_json }
    end
    AzureDevops::FederatedTokenExchange.call(tenant_id: tenant, client_id: SecureRandom.uuid, company: company)

    get "/oidc/azure-devops/jwks"
    jwks = JWT::JWK::Set.new(response.parsed_body)
    claims, = JWT.decode(assertion, nil, true, algorithms: [ "RS256" ], jwks: jwks,
                                               iss: AzureDevops::FederationConfig.issuer_url, verify_iss: true,
                                               aud: "api://AzureADTokenExchange", verify_aud: true)

    assert_equal AzureDevops::FederatedSubject.for(company), claims["sub"]
  end

  test "is not found where the deployment cannot be an issuer" do
    with_azure_devops_enabled

    get "/oidc/azure-devops/.well-known/openid-configuration"
    assert_response :not_found

    get "/oidc/azure-devops/jwks"
    assert_response :not_found
  end
end
