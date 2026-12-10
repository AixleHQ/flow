# frozen_string_literal: true

module ToolOutputs
  class AgentRowResource < BaseResource
    typelize_from Agent

    attributes :id, :name, :title

    typelize :string
    attribute(:scope, &:scope_type)
  end
end
