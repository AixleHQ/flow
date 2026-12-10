# frozen_string_literal: true

module ToolOutputs
  # create_workflow_step: the new step and the wiring it was saved with.
  class CreatedStepResource < BaseResource
    typelize_from Step
    typelize(**StepResource::ID_LISTS.index_with { "number[]" },
             input_asset_specs: "Record<string, unknown>[]", output_asset_specs: "Record<string, unknown>[]")

    attributes :id, :workflow_id, :name, :position, :tool_ids, :skill_ids, :mcp_server_ids, :repository_ids,
               :asset_ids, :input_asset_specs, :output_asset_specs, :on_failure, :max_retries, :skip_policy,
               :config_item_ids, :aws_oidc_role_ids, :google_role_ids, :azure_role_ids, :integration_ids,
               :tracker_ids, :page_ids, :edit_page_ids, :depends_on_step_ids, :bmad_enabled,
               :allow_non_interactive, :required_agent_runtime, :preferred_model, :reasoning_effort, :runner_id
  end
end
