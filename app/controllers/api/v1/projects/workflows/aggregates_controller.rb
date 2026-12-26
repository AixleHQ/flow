# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Workflows
        # The builder's Save: the whole workflow — its fields, every step in
        # order and each step's sub-steps — in one request, applied in one
        # transaction and recorded as one version. `base_version` is the version
        # the editor loaded; a newer one answers 409 instead of overwriting.
        class AggregatesController < Workflows::ApplicationController
          STEP_FIELDS = [
            :id, :key, :name, :instructions, :agent_id, :allow_non_interactive, :skip_policy, :on_failure,
            :max_retries, :bmad_enabled, :required_agent_runtime, :preferred_model, :reasoning_effort, :runner_id,
            :interface,
            { input_asset_specs: %i[name asset_type required],
              output_asset_specs: %i[name asset_type required name_pattern],
              tool_ids: [], mcp_server_ids: [], skill_ids: [], asset_ids: [], repository_ids: [],
              config_item_ids: [], aws_oidc_role_ids: [], google_role_ids: [], azure_role_ids: [], integration_ids: [], tracker_ids: [], page_ids: [], edit_page_ids: [], depends_on_step_ids: [],
              mcp_tool_limits: {}, sub_steps: %i[id name instructions required] }
          ].freeze

          def self.permitted(params)
            params.require(:aggregate).permit(:name, :description, :runner_id, config: {}, steps: STEP_FIELDS).to_h
          end

          def update
            workflow = current_workflow
            payload = aggregate_params
            WorkflowAggregateSave.new(workflow, payload).validate!
            version = Versions.save!(workflow, actor: version_actor, base_version: params.require(:base_version)) do
              WorkflowAggregateSave.new(workflow, payload).apply!
            end
            workflow.reload

            render json: {
              workflow: WorkflowResource.new(workflow).to_h,
              steps: workflow.steps.not_deleted.includes(:sub_steps, :resource_links).map { |s| StepResource.new(s).to_h },
              currentVersionNumber: workflow.current_version_number,
              versionCreated: version.present?,
              issues: DataFlow::Check.for_workflow(workflow, project: current_project).issues.map(&:as_json)
            }
          rescue WorkflowAggregateSave::Invalid => e
            render_json_error(:unprocessable_content, "workflow_invalid", e.message)
          end

          # The same check as after a Save, over the editor's unsaved payload, so
          # the builder can show what a run would trip on while it is edited.
          def check
            issues = DataFlow::Check.for_payload(current_workflow, aggregate_params, project: current_project).issues
            render json: { issues: issues.map(&:as_json) }
          end

          private

          def aggregate_params
            self.class.permitted(params)
          end
        end
      end
    end
  end
end
