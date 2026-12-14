# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Workflows
        # The builder's Suggest models window (docs/design/workflow-model-recommendations.md): rates
        # the editor's unsaved steps and suggests, per runtime the viewer has connected, the cheapest
        # model that is enough for each. Suggestions change nothing; the editor applies them.
        class ModelSuggestionsController < Workflows::ApplicationController
          def create
            raise ActiveRecord::RecordNotFound unless ModelSuggestions.enabled?

            render json: ModelSuggestions::Suggester.new(
              workflow: current_workflow, project: current_project, membership: viewer_membership,
              payload: AggregatesController.permitted(params)
            ).call
          end

          private

          def viewer_membership
            current_user.active_memberships.find { |m| m.company_id == current_project.company_id }
          end
        end
      end
    end
  end
end
