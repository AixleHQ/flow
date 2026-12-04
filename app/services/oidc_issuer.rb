# frozen_string_literal: true

# Flow as an OpenID Connect issuer that a customer's cloud trusts instead of holding a
# key: AWS OIDC (docs/design/aws-oidc-integration.md §5), Google Workspace & Cloud
# (docs/design/google-integration.md §5) and Azure DevOps federation
# (docs/design/azure-devops-integration.md §15). Every issuer lives under PATH_PREFIX on
# the deployment's own host and signs with the one key set in SigningKeys; only the
# issuer string, the audience and the subject differ.
module OidcIssuer
  PATH_PREFIX = "/oidc"
  STANDARD_CLAIMS = %w[iss aud sub iat nbf exp jti].freeze

  module_function

  def url(key)
    "#{Settings.protocol}://#{Settings.domain}#{PATH_PREFIX}/#{key}"
  end

  def integration_url(integration)
    url(integration.oidc_issuer_key)
  end

  def discovery(issuer, claims: [])
    {
      issuer: issuer,
      jwks_uri: "#{issuer}/jwks",
      response_types_supported: %w[id_token],
      subject_types_supported: %w[public],
      id_token_signing_alg_values_supported: %w[RS256],
      claims_supported: STANDARD_CLAIMS + claims
    }
  end

  # The integration an issuer key names, only while it is connected: disconnecting is then
  # a kill switch the customer's cloud enforces, not just Flow.
  def find_active_integration(issuer_key)
    return nil if issuer_key.blank?

    Integration.where(provider: Integration::OIDC_ISSUER_PROVIDERS, status: :active)
               .find_by("settings->>'issuer_key' = ?", issuer_key)
  end
end
