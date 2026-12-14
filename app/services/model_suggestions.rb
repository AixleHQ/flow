# frozen_string_literal: true

# For each step of a workflow, the cheapest model of each of the viewer's runtimes that is enough
# for it (docs/design/workflow-model-recommendations.md).
module ModelSuggestions
  module_function

  # The decision model that rates the steps needs a key; a deployment without one has no
  # suggestions and the builder shows no button.
  def enabled? = Settings.model_suggestions&.jev_api_key.present?
end
