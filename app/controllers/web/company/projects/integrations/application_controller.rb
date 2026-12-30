# frozen_string_literal: true

# The JSON lookups behind a provider's connect and edit dialogs. A provider's refusal is
# answered to the dialog; the form actions, which redirect instead, are IntegrationsController's.
class Web::Company::Projects::Integrations::ApplicationController < Web::Company::Projects::ApplicationController
  include IntegrationServices

  private

  def render_provider_error(error)
    render_json_error(:unprocessable_content, error.try(:code) || "validation_failed", error.message)
  end
end
