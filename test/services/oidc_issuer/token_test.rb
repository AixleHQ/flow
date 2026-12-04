# frozen_string_literal: true

require "test_helper"

module OidcIssuer
  class TokenTest < ActiveSupport::TestCase
    ISSUER = "https://flow.example.com/oidc/azure-devops"

    test "a token for any audience verifies against the one published key set" do
      freeze_time do
        minted = Token.mint(issuer: ISSUER, audience: "api://AzureADTokenExchange", subject: "aixle:company:x",
                            claims: { "extra" => "kept", iss: "ignored" })
        payload, header = JWT.decode(minted.token, nil, true, algorithms: [ "RS256" ],
                                                              jwks: JWT::JWK::Set.new(JSON.parse(SigningKeys.jwks.to_json)),
                                                              aud: "api://AzureADTokenExchange", verify_aud: true,
                                                              iss: ISSUER, verify_iss: true)

        assert_equal "aixle:company:x", payload["sub"]
        assert_equal "kept", payload["extra"]
        assert_equal Time.current.to_i + Token::LIFETIME.to_i, payload["exp"]
        assert_equal minted.jti, payload["jti"]
        assert_equal OidcSigningKey.in_state("current").first.kid, header["kid"]
      end
    end
  end
end
