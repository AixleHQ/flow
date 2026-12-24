# frozen_string_literal: true

class Web::Company::Projects::Integrations::JiraController < Web::Company::Projects::Integrations::ApplicationController
  connect_deadline only: %i[jira_inspect jira_projects]

  rescue_from Jira::Error, Jira::IntegrationService::ConfigurationError, with: :render_provider_error

  # What a service account's credential reaches on a site, before anything is
  # saved: the dialog shows the projects to pick from.
  def jira_inspect
    inspection = jira_service.inspect_service_account(
      site_url: params[:site_url].to_s, client_id: params[:client_id].to_s, client_secret: params[:client_secret].to_s
    )
    render json: { site: inspection.site, identity: inspection.identity.slice(:id, :name), projects: inspection.projects }
  end

  # The projects a Jira connection can see — the picker that finishes a 3LO
  # connection, or changes one.
  def jira_projects
    integration = Integration.for_project(current_project).where(provider: :jira).find(params[:id])
    render json: { projects: jira_service.available_projects(integration, cloud_id: params[:cloud_id].presence) }
  end
end
