# frozen_string_literal: true

# The OpenID Connect discovery document and JWKS of a Cloud access integration's issuer
# (docs/design/cloud-access-integration.md). Public: AWS STS and Google STS fetch both without
# credentials. 404 for an unknown or disconnected integration.
class OidcIssuer::IssuerController < ActionController::API
  before_action :load_integration

  def discovery
    expires_in 5.minutes, public: true
    render json: OidcIssuer.discovery(OidcIssuer.integration_url(@integration), claims: GoogleAccess::Token::CLAIMS)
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
