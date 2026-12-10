# frozen_string_literal: true

module ToolOutputs
  class WorkflowRunStepResource < BaseResource
    typelize_from StepRun

    attributes :id

    typelize "string | null"
    attribute(:step) { |step_run| step_run.step&.name }

    attributes :state, :started_at, :completed_at
  end
end
