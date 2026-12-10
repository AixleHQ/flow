# frozen_string_literal: true

module ToolOutputs
  # get_workflow_step: one step with every wiring field and its sub-steps.
  class StepResource < BaseResource
    ID_LISTS = %i[tool_ids skill_ids mcp_server_ids config_item_ids aws_oidc_role_ids google_role_ids azure_role_ids
                  integration_ids tracker_ids page_ids edit_page_ids depends_on_step_ids repository_ids
                  asset_ids].freeze

    typelize_from Step
    typelize(**ID_LISTS.index_with { "number[]" },
             input_asset_specs: "Record<string, unknown>[]", output_asset_specs: "Record<string, unknown>[]")

    attributes :id, :workflow_id, :name, :position

    typelize :number
    attribute(:workflow_version_number) { |step| step.workflow.current_version_number }

    attributes :instructions

    one :agent, resource: StepAgentResource

    attributes :tool_ids, :skill_ids, :mcp_server_ids, :config_item_ids, :aws_oidc_role_ids, :google_role_ids,
               :azure_role_ids, :integration_ids, :tracker_ids, :page_ids, :edit_page_ids, :depends_on_step_ids,
               :bmad_enabled, :allow_non_interactive, :max_retries, :on_failure, :skip_policy, :preferred_model,
               :required_agent_runtime, :reasoning_effort, :runner_id, :repository_ids, :input_asset_specs,
               :output_asset_specs, :asset_ids

    many :sub_steps, proc { |sub_steps| sub_steps.active.order(:position) }, resource: SubStepResource
  end
end
