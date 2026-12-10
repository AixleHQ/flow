# frozen_string_literal: true

module ToolOutputs
  # The agent a workflow step runs as.
  class StepAgentResource < BaseResource
    typelize_from Agent

    attributes :id, :title
  end
end
