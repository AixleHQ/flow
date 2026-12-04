# frozen_string_literal: true

# The OpenID Connect discovery document and JWKS of an AWS OIDC or Google Workspace & Cloud
# integration's issuer (docs/design/aws-oidc-integration.md §5.1,
# docs/design/google-integration.md §5.1). Public: AWS STS and Google STS fetch both without
# credentials. 404 for an unknown or disconnected integration.
class OidcIssuer::IssuerController < ActionController::API
  before_action :load_integration

  def discovery
    expires_in 5.minutes, public: true
    url = OidcIssuer.integration_url(@integration)
    claims = @integration.google? ? GoogleAccess::Token::CLAIMS : []
    render json: OidcIssuer.discovery(url, claims: claims)
  end

  def jwks
    expires_in 5.minutes, public: true
    render json: OidcIssuer::SigningKeys.jwks
  end

  private

  def load_integration
    @integration = OidcIssuer.find_active_integration(params[:issuer_key])
    head :not_found if @integration.nil?
  end
end
