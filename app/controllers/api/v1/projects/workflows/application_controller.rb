# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Workflows
        class ApplicationController < Api::V1::Projects::ApplicationController
          rescue_from WorkflowAggregateSave::Invalid do |error|
            render_json_error(:unprocessable_content, "workflow_invalid", error.message)
          end

          private

          def versioned(&)
            Versions.save!(current_workflow, actor: version_actor, base_version: params[:base_version], &)
          end

          def current_workflow
            @current_workflow ||= current_project.workflows.active.find(params[:workflow_id])
          end

          def step_params
            params.require(:step).permit(
              :name, :instructions, :position, :agent_id,
              :allow_non_interactive, :skip_policy, :on_failure, :max_retries,
              :bmad_enabled, :required_agent_runtime, :preferred_model, :reasoning_effort, :runner_id, :interface,
              input_asset_specs: [ :name, :asset_type, :required ],
              output_asset_specs: [ :name, :asset_type, :required, :name_pattern, :min_size, { required_sections: [] } ],
              tool_ids: [], mcp_server_ids: [], skill_ids: [], asset_ids: [], repository_ids: [],
              config_item_ids: [], aws_oidc_role_ids: [], google_role_ids: [], azure_role_ids: [], integration_ids: [], tracker_ids: [], page_ids: [], edit_page_ids: [],
              depends_on_step_ids: [], mcp_tool_limits: {},
              sub_steps_attributes: %i[id position name instructions required _destroy]
            )
          end
        end
      end
    end
  end
end
