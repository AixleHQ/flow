# frozen_string_literal: true

require "test_helper"

# AWS STS and Google STS fetch these two documents without credentials; anything but a
# connected integration must look like nothing is there.
class OidcIssuer::IssuerTest < ActionDispatch::IntegrationTest
  setup do
    @integration = create(:integration, :aws_oidc)
    @key = @integration.oidc_issuer_key
  end

  test "the discovery document names this integration's issuer and its JWKS" do
    get "/oidc/#{@key}/.well-known/openid-configuration"

    assert_response :ok
    doc = JSON.parse(response.body)
    assert_equal OidcIssuer.integration_url(@integration), doc["issuer"]
    assert_equal "#{doc['issuer']}/jwks", doc["jwks_uri"]
    assert_equal [ "RS256" ], doc["id_token_signing_alg_values_supported"]
    assert_match(/public/, response.headers["Cache-Control"])
  end

  test "a Google integration's issuer also lists the claims a provider's mapping reads" do
    google = create(:integration, :google)

    get "/oidc/#{google.oidc_issuer_key}/.well-known/openid-configuration"

    assert_response :ok
    doc = JSON.parse(response.body)
    assert_equal OidcIssuer.integration_url(google), doc["issuer"]
    assert_empty GoogleAccess::Token::CLAIMS - doc["claims_supported"]
    assert_not_includes JSON.parse(get_discovery(@key))["claims_supported"], "flow_kind"
  end

  test "the JWKS lists the instance's published keys" do
    get "/oidc/#{@key}/jwks"

    assert_response :ok
    assert_equal OidcIssuer::SigningKeys.jwks[:keys].map { |jwk| jwk["kid"] },
                 JSON.parse(response.body)["keys"].map { |jwk| jwk["kid"] }
  end

  test "an unknown key and a disconnected integration answer 404" do
    get "/oidc/nope/jwks"
    assert_response :not_found

    @integration.update!(status: "inactive")
    get "/oidc/#{@key}/.well-known/openid-configuration"
    assert_response :not_found
  end

  private

  def get_discovery(key)
    get "/oidc/#{key}/.well-known/openid-configuration"
    response.body
  end
end
