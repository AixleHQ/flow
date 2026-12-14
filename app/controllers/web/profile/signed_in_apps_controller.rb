# frozen_string_literal: true

# Signs one of Aixle's own apps (Aixle Work, the CLI) out of the account: the
# grant that signed it in ends, with its MCP access if it had any.
class Web::Profile::SignedInAppsController < Web::ApplicationController
  before_action :require_auth

  def destroy
    grant = current_user.mcp_auth_grants.active.signing_in_apps.find(params[:id])
    return redirect_to(security_profile_path, alert: "Apps cannot be signed out while impersonating.") if impersonated?

    grant.revoke!
    redirect_to security_profile_path, notice: "#{grant.client_name} signed out"
  end

  private

  def require_auth
    redirect_to login_path unless signed_in?
  end
end
