# frozen_string_literal: true

module ToolOutputs
  # get_workflow: a workflow's definition with its steps and sub-steps. The handler loads the
  # steps and passes them in params[:steps].
  class WorkflowResource < BaseResource
    BASE_LISTS = %i[base_tool_ids base_skill_ids base_mcp_server_ids base_repository_ids base_config_item_ids
                    base_aws_oidc_role_ids base_google_role_ids base_azure_role_ids base_integration_ids
                    base_tracker_ids base_page_ids base_edit_page_ids base_asset_ids].freeze

    typelize_from Workflow
    typelize(**BASE_LISTS.index_with { "number[]" }, inherit_all_project_resources: :boolean)

    attributes :id, :name, :description, :published_at, :current_version_number

    typelize "number | null"
    attribute(:draft_workflow_id) { |workflow| workflow.open_draft&.id }

    typelize "number | null"
    attribute(:draft_of_workflow_id, &:draft_of_id)

    attributes(*BASE_LISTS, :inherit_all_project_resources)

    typelize :number
    attribute(:steps_count) { params[:steps].size }

    many :steps, source: proc { |params| params[:steps] }, resource: WorkflowStepResource
  end
end
