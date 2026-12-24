# frozen_string_literal: true

class Web::Company::Projects::Integrations::LinearController < Web::Company::Projects::Integrations::ApplicationController
  rescue_from Trackers::Error, Linear::IntegrationService::ConfigurationError, with: :render_provider_error

  # Who an API key acts as and the teams it can see, before anything is saved.
  def linear_inspect
    inspection = linear_service.inspect_api_key(api_key: params[:api_key].to_s)
    identity = inspection.identity
    render json: { identity: { id: identity[:id], name: identity[:name] }, organization: identity[:organization],
                   teams: inspection.teams }
  end

  # The teams a Linear connection can see — the picker that finishes an OAuth
  # connection, or changes one.
  def linear_teams
    integration = Integration.for_project(current_project).where(provider: :linear).find(params[:id])
    render json: { teams: linear_service.available_teams(integration) }
  end
end
