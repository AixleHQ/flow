# frozen_string_literal: true

module AzureAccess
  # What a failed exchange means and what to change, for the integration page's Verify and for
  # the step that asked. Entra's own words come last.
  module Explanation
    module_function

    def call(error, role:)
      issuer = OidcIssuer.integration_url(role.integration)
      case error
      when TrustError
        trust(error, role, issuer)
      when IdentityError
        "Entra has no enabled application #{role.client_id} in directory #{role.tenant_id}. Check both IDs on the " \
        "role. Entra said: #{error.message}"
      when ResourceError
        "Entra knows no such resource. Use arm, graph, storage, keyvault or the resource's URI. " \
        "Entra said: #{error.message}"
      else
        "Microsoft Entra did not issue a token: #{error.message}"
      end
    end

    def failure_kind(error)
      error.class.name.demodulize.underscore.delete_suffix("_error")
    end

    def trust(error, role, issuer)
      expected = "issuer #{issuer}, subject #{role.subject} and audience #{AzureRole::AUDIENCE}"
      case error.entra_code
      when "70025"
        "The identity #{role.client_id} has no federated credential. Add one with #{expected}. Entra said: " \
        "#{error.message}"
      when "700027", "50027"
        "Entra could not check Flow's signature. The issuer #{issuer} must be reachable from the internet over " \
        "HTTPS and the integration connected. Entra said: #{error.message}"
      else
        "No federated credential on #{role.client_id} matches this role. It must have exactly #{expected}: Entra " \
        "compares them case-sensitively, and a new credential can take a minute to apply. Entra said: " \
        "#{error.message}"
      end
    end
  end
end
