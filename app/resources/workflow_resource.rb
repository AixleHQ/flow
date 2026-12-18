# frozen_string_literal: true

class WorkflowResource < ApplicationResource
  attributes :id, :name, :description

  typelize "Record<string, unknown>"
  attribute :config do |workflow|
    workflow.linked_config
  end

  attributes :scope_type, :scope_id, :current_version_number, :created_at, :updated_at, :runner_id

  typelize "string | null"
  attribute :archived_at do |workflow|
    workflow.deleted_at
  end

  typelize %w[system company project]
  attribute :scope_indicator do |workflow|
    workflow.scope_indicator
  end

  typelize :number
  attribute :steps_count do |workflow|
    workflow.steps.select { |s| s.deleted_at.nil? }.size
  end

  typelize :number
  attribute :runs_count do |workflow|
    workflow.run_stats.count
  end

  typelize "string | null"
  attribute :last_run_at do |workflow|
    workflow.run_stats.last_at
  end

  typelize "string | null"
  attribute :last_run_status do |workflow|
    workflow.run_stats.last_state
  end

  typelize :boolean
  attribute :has_active_runs do |workflow|
    workflow.run_stats.active
  end

  typelize "string | null"
  attribute :description_excerpt do |workflow|
    workflow.description&.truncate(100)
  end

  typelize :boolean
  attribute :inherit_all_project_resources do |workflow|
    workflow.inherit_all_project_resources
  end

  typelize "number[]"
  attribute :base_tool_ids do |workflow|
    workflow.base_tool_ids
  end

  typelize "number[]"
  attribute :base_skill_ids do |workflow|
    workflow.base_skill_ids
  end

  typelize "number[]"
  attribute :base_mcp_server_ids do |workflow|
    workflow.base_mcp_server_ids
  end

  typelize "Record<string, string[]>"
  attribute :base_mcp_tool_limits do |workflow|
    workflow.base_mcp_tool_limits.transform_keys(&:to_s)
  end

  typelize "number[]"
  attribute :base_repository_ids do |workflow|
    workflow.base_repository_ids
  end

  typelize "number[]"
  attribute :base_asset_ids do |workflow|
    workflow.base_asset_ids
  end

  typelize "number[]"
  attribute :base_config_item_ids do |workflow|
    workflow.base_config_item_ids
  end

  typelize "number[]"
  attribute :base_aws_oidc_role_ids do |workflow|
    workflow.base_aws_oidc_role_ids
  end

  typelize "number[]"
  attribute :base_google_role_ids do |workflow|
    workflow.base_google_role_ids
  end

  typelize "number[]"
  attribute :base_azure_role_ids do |workflow|
    workflow.base_azure_role_ids
  end

  typelize "number[]"
  attribute :base_page_ids do |workflow|
    workflow.base_page_ids
  end

  typelize "number[]"
  attribute :base_edit_page_ids do |workflow|
    workflow.base_edit_page_ids
  end

  typelize "number[]"
  attribute :base_integration_ids do |workflow|
    workflow.base_integration_ids
  end

  typelize "number[]"
  attribute :base_tracker_ids do |workflow|
    workflow.base_tracker_ids
  end
end
