# frozen_string_literal: true

class Web::Company::Projects::Integrations::GithubController < Web::Company::Projects::Integrations::ApplicationController
  rescue_from Trackers::Error, Github::IntegrationService::ConfigurationError, with: :render_provider_error

  # The organization projects a GitHub App connection can put on the Trackers
  # page, and the ones it already covers.
  def github_projects
    integration = Integration.for_project(current_project).where(provider: :github).find(params[:id])
    render json: { projects: github_service.available_projects(integration),
                   selected: Array(integration.settings.to_h["github_projects"]).pluck("id") }
  end
end
