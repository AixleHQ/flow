# frozen_string_literal: true

class StepResource < ApplicationResource
  attributes :id, :name, :instructions, :position,
             :allow_non_interactive, :skip_policy, :on_failure, :max_retries,
             :bmad_enabled, :preferred_model, :reasoning_effort, :runner_id, :interface,
             :created_at, :updated_at

  typelize "number[]"
  attribute :repository_ids do |step|
    step.repository_ids || []
  end

  typelize "number[]"
  attribute :depends_on_step_ids do |step|
    step.depends_on_step_ids || []
  end

  typelize "Array<{ name: string; assetType: string; required: boolean }>"
  attribute :input_asset_specs do |step|
    asset_specs(step.input_asset_specs)
  end

  typelize "Array<{ name: string; assetType: string; required: boolean; namePattern?: string | null }>"
  attribute :output_asset_specs do |step|
    asset_specs(step.output_asset_specs)
  end

  # A spec that matches by name_pattern alone is stored without a name.
  def asset_specs(value)
    DataFlow::AssetSpec.list(value).map { |spec| { "name" => "" }.merge(spec.to_h) }
  end

  attribute :agent_id do |step|
    step.agent_id
  end

  attribute :required_agent_runtime do |step|
    step.required_agent_runtime
  end

  typelize "number[]"
  attribute :tool_ids do |step|
    step.tool_ids || []
  end

  typelize "number[]"
  attribute :mcp_server_ids do |step|
    step.mcp_server_ids || []
  end

  typelize "Record<string, string[]>"
  attribute :mcp_tool_limits do |step|
    step.mcp_tool_limits.transform_keys(&:to_s)
  end

  typelize "number[]"
  attribute :skill_ids do |step|
    step.skill_ids || []
  end

  typelize "number[]"
  attribute :config_item_ids do |step|
    step.config_item_ids || []
  end

  typelize "number[]"
  attribute :aws_oidc_role_ids do |step|
    step.aws_oidc_role_ids || []
  end

  typelize "number[]"
  attribute :google_role_ids do |step|
    step.google_role_ids || []
  end

  typelize "number[]"
  attribute :azure_role_ids do |step|
    step.azure_role_ids || []
  end

  typelize "number[]"
  attribute :page_ids do |step|
    step.page_ids || []
  end

  typelize "number[]"
  attribute :edit_page_ids do |step|
    step.edit_page_ids || []
  end

  typelize "number[]"
  attribute :integration_ids do |step|
    step.integration_ids || []
  end

  typelize "number[]"
  attribute :tracker_ids do |step|
    step.tracker_ids || []
  end

  typelize "number[]"
  attribute :asset_ids do |step|
    step.asset_ids || []
  end

  typelize "SubStep[]"
  attribute :sub_steps do |step|
    step.sub_steps.select { |ss| ss.deleted_at.nil? }.map do |ss|
      SubStepResource.new(ss).to_h
    end
  end
end
