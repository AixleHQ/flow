# frozen_string_literal: true

# The provider services of the current project, for the Integrations page's form actions
# and for the JSON lookups behind its dialogs.
module IntegrationServices
  extend ActiveSupport::Concern

  private

  def jira_service
    Jira::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  def linear_service
    Linear::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  def gitlab_service
    Gitlab::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  def github_service
    Github::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  def coder_service
    Coder::Interface.integration_service(company: current_company, connected_by: current_user, project: current_project)
  end

  def azure_integration_service
    AzureDevops::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  def azure_connection(id)
    Integration.for_project(current_project).where(provider: :azure_devops).find(id)
  end
end
