# frozen_string_literal: true

# Company settings → Google Workspace (docs/design/google-personal-connections.md §7): the
# company's own Google client, whether its people may connect their own accounts and with
# which permissions, and who did.
class Web::Company::GoogleWorkspacesController < Web::Company::ApplicationController
  def show
    integration = GoogleWorkspace.integration_for(current_company)
    client = integration&.oauth_client
    allowed = GoogleWorkspace.allowed_presets(current_company).map(&:key)
    render inertia: "Company/Settings/GoogleWorkspacePage", props: {
      company: { name: current_company.name },
      callback_url: "#{Settings.protocol}://#{Settings.domain}/oauth/callback",
      client: client && { client_id: client.client_id },
      personal_connections: integration&.settings.to_h["personal_connections"] == true,
      presets: GoogleWorkspace::PRESETS.map do |preset|
        { key: preset.key, label: preset.label, description: preset.description, writes: preset.writes,
          allowed: allowed.include?(preset.key) }
      end,
      connections: GoogleWorkspace.connections_of(current_company).map { |credential| connection_props(credential) }
    }
  end

  def update
    GoogleWorkspace.save!(
      company: current_company, actor: current_user, client_id: params[:client_id],
      client_secret: params[:client_secret], personal_connections: params[:personal_connections] == true,
      presets: params[:presets], request: request
    )
    redirect_to company_settings_google_workspace_path, notice: "Google Workspace saved."
  rescue GoogleWorkspace::Error, ActiveRecord::RecordInvalid => e
    redirect_to company_settings_google_workspace_path, inertia: { errors: { base: e.message } }
  end

  def destroy
    GoogleWorkspace.remove!(company: current_company, actor: current_user, request: request)
    redirect_to company_settings_google_workspace_path,
                notice: "Google Workspace client removed. Every connection made through it has ended."
  end

  def remove_connection
    GoogleWorkspace.remove_connection!(company: current_company, credential_id: params[:id], actor: current_user,
                                       request: request)
    redirect_to company_settings_google_workspace_path, notice: "Connection removed."
  rescue ActiveRecord::RecordNotFound
    redirect_to company_settings_google_workspace_path, alert: "That connection is already gone."
  end

  private

  def connection_props(credential)
    {
      id: credential.id, name: credential.owner&.name, account: credential.account_login,
      permissions: GoogleWorkspace.presets_granted(credential.scopes),
      status: credential.active? ? "connected" : "needs_reconnect",
      connected_at: credential.created_at.utc.iso8601
    }
  end
end
