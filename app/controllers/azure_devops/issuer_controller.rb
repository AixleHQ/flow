# frozen_string_literal: true

# The OpenID Connect discovery document and JWKS of the issuer customer-owned Entra
# apps trust (docs/design/azure-devops-integration.md §15.1). Public: Entra fetches
# both without credentials. 404 where the deployment cannot be an issuer.
class AzureDevops::IssuerController < ActionController::API
  before_action :require_federation

  def discovery
    expires_in 5.minutes, public: true
    render json: AzureDevops::FederationConfig.discovery
  end

  def jwks
    expires_in 5.minutes, public: true
    render json: OidcIssuer::SigningKeys.jwks
  end

  private

  def require_federation
    head :not_found unless AzureDevops::FederationConfig.enabled?
  end
end
