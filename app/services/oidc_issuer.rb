# frozen_string_literal: true

# Flow as an OpenID Connect issuer that a customer's cloud trusts instead of holding a
# key: AWS OIDC (docs/design/aws-oidc-integration.md §5) and Azure DevOps federation
# (docs/design/azure-devops-integration.md §15). Every issuer lives under PATH_PREFIX on
# the deployment's own host and signs with the one key set in SigningKeys; only the
# issuer string, the audience and the subject differ.
module OidcIssuer
  PATH_PREFIX = "/oidc"

  module_function

  def url(key)
    "#{Settings.protocol}://#{Settings.domain}#{PATH_PREFIX}/#{key}"
  end

  def discovery(issuer)
    {
      issuer: issuer,
      jwks_uri: "#{issuer}/jwks",
      response_types_supported: %w[id_token],
      subject_types_supported: %w[public],
      id_token_signing_alg_values_supported: %w[RS256],
      claims_supported: %w[iss aud sub iat nbf exp jti]
    }
  end
end
