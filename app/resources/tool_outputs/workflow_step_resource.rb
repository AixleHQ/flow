# frozen_string_literal: true

module ToolOutputs
  # A step as get_workflow lists it, the rest of its wiring left to get_workflow_step. Instructions
  # stay whole: a caller that reads a workflow and writes a step back would otherwise drop the tail
  # it never saw, without knowing.
  class WorkflowStepResource < BaseResource
    ID_LISTS = %i[tool_ids skill_ids mcp_server_ids repository_ids depends_on_step_ids].freeze

    typelize_from Step
    typelize(**ID_LISTS.index_with { "number[]" })

    attributes :id, :name, :position, :instructions

    one :agent, resource: StepAgentResource

    attributes(*ID_LISTS)

    many :sub_steps, proc { |sub_steps| sub_steps.reject(&:deleted_at) }, resource: SubStepResource
  end
end
