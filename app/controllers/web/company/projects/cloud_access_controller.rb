# frozen_string_literal: true

# A project's Cloud access integration (docs/design/cloud-access-integration.md): one issuer
# that the project's AWS accounts and Google Cloud projects trust. Disconnecting keeps the
# issuer and the roles and makes the issuer answer 404, so every cloud refuses every token
# until it is connected again; removing it is the Integrations page's own Remove.
class Web::Company::Projects::CloudAccessController < Web::Company::Projects::ApplicationController
  def connect
    integration = Integration.find_or_initialize_by(company: current_project.company, project: current_project,
                                                    provider: "cloud_access")
    integration.assign_attributes(name: Integration::CLOUD_ACCESS_NAME, status: "active",
                                  connected_by: integration.connected_by || current_user)
    if integration.save
      redirect_to integrations_page, notice: "#{Integration::CLOUD_ACCESS_NAME} connected"
    else
      redirect_to integrations_page, alert: integration.errors.full_messages.to_sentence
    end
  end

  def disconnect
    Integration.find_by!(project: current_project, provider: "cloud_access").update!(status: "inactive")
    redirect_to integrations_page,
                notice: "#{Integration::CLOUD_ACCESS_NAME} disconnected: every cloud now refuses tokens from this project"
  end

  private

  def integrations_page
    company_project_integrations_path(current_project)
  end
end
