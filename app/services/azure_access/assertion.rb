# frozen_string_literal: true

module AzureAccess
  # The JWT Entra accepts as the client assertion of an Azure role: the project's issuer, the
  # audience a federated identity credential names by default, and the role's own subject
  # (docs/design/cloud-access-integration.md §4.1).
  module Assertion
    module_function

    def mint(role:, lifetime: OidcIssuer::Token::LIFETIME, claims: {})
      OidcIssuer::Token.mint(issuer: OidcIssuer.integration_url(role.integration), audience: AzureRole::AUDIENCE,
                             subject: role.subject, claims: claims.compact.transform_values(&:to_s), lifetime: lifetime)
    end
  end
end
