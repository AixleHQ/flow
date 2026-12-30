# frozen_string_literal: true

class Web::Company::Projects::Integrations::CoderController < Web::Company::Projects::Integrations::ApplicationController
  rescue_from Coder::Errors::IntegrationConnectionError, with: :render_provider_error

  # The templates the stored token of a connected Coder integration can see, for its settings form.
  def coder_template_list
    integration = Integration.for_project(current_project).where(provider: :coder).find(params[:id])
    render json: { templates: coder_service.templates_of(integration) }
  end

  # The templates a Coder token can see, for the connect form's select. The token is not
  # saved yet, so the form sends the URL and the token it just collected.
  def coder_templates
    names = coder_service.templates(coder_url: params[:coder_url].to_s, session_token: params[:session_token].to_s)
    render json: { templates: names, suggestedPrefix: Coder::Interface.suggest_prefix(current_project.name) }
  end
end
