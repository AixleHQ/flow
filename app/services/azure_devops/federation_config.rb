# frozen_string_literal: true

module AzureDevops
  # This deployment as the OIDC issuer a customer-owned Entra app trusts through a
  # federated credential (docs/design/azure-devops-integration.md §15). It is one of
  # Flow's OidcIssuer issuers: same host, same `/oidc/` prefix and the same signing
  # keys as AWS OIDC.
  #
  # One issuer for every company: Entra matches the credential's subject exactly, so
  # the subject (FederatedSubject), not the issuer, tells companies apart.
  #
  # Like the rest of the integration there is no enable flag. Entra fetches the
  # discovery document and the keys itself, anonymously, over HTTPS, so the option is
  # offered exactly when the deployment is an HTTPS origin Azure can reach.
  module FederationConfig
    AUDIENCE = "api://AzureADTokenExchange"
    ISSUER_KEY = "azure-devops"

    module_function

    def enabled?
      Settings.protocol.to_s == "https" && AppConfig.reachable_from_azure?(issuer_url)
    end

    def issuer_url = OidcIssuer.url(ISSUER_KEY)

    def audience
      Settings.azure_devops&.federation&.audience.presence || AUDIENCE
    end

    def discovery = OidcIssuer.discovery(issuer_url)
  end
end
