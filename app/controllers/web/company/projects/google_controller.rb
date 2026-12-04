# frozen_string_literal: true

# A project's Google Workspace & Cloud integration (docs/design/google-integration.md §8).
# Disconnecting keeps the issuer and the roles and makes the issuer answer 404, so Google
# STS refuses every token until it is connected again; removing it is the Integrations
# page's own Remove.
class Web::Company::Projects::GoogleController < Web::Company::Projects::ApplicationController
  NAME = "Google Workspace & Cloud"

  def connect
    integration = Integration.find_or_initialize_by(company: current_project.company, project: current_project,
                                                    provider: "google")
    integration.assign_attributes(name: NAME, status: "active", connected_by: integration.connected_by || current_user)
    if integration.save
      redirect_to integrations_page, notice: "#{NAME} connected"
    else
      redirect_to integrations_page, alert: integration.errors.full_messages.to_sentence
    end
  end

  def disconnect
    connection!.update!(status: "inactive")
    redirect_to integrations_page, notice: "#{NAME} disconnected: Google now refuses every token from this project"
  end

  private

  def connection!
    Integration.find_by!(project: current_project, provider: "google")
  end

  def integrations_page
    company_project_integrations_path(current_project)
  end
end
