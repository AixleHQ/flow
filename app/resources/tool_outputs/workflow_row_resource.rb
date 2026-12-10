# frozen_string_literal: true

module ToolOutputs
  # One row of list_workflows. params[:step_counts] is { workflow_id => count }, counted for the
  # whole page in one grouped query.
  class WorkflowRowResource < BaseResource
    typelize_from Workflow

    attributes :id, :name, :description

    typelize :string
    attribute(:scope, &:scope_type)

    typelize :number
    attribute(:steps_count) { |workflow| params[:step_counts].fetch(workflow.id, 0) }
  end
end
