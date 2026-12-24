# frozen_string_literal: true

class Web::Company::Projects::Integrations::GitlabController < Web::Company::Projects::Integrations::ApplicationController
  rescue_from Trackers::Error, Gitlab::IntegrationService::ConnectionError, with: :render_provider_error

  # The projects a GitLab connection can track, and the ones it does.
  def gitlab_projects
    integration = Integration.for_project(current_project).where(provider: :gitlab).find(params[:id])
    render json: { projects: gitlab_service.available_projects(integration),
                   selected: Array(integration.settings.to_h["gitlab_trackers"]).map { |t| t.slice("id", "board_id") } }
  end

  def gitlab_boards
    integration = Integration.for_project(current_project).where(provider: :gitlab).find(params[:id])
    render json: { boards: gitlab_service.boards(integration, params[:gitlab_project_id].to_s) }
  end
end
