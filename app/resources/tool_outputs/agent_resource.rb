# frozen_string_literal: true

module ToolOutputs
  # get_agent. Agents have no description column: what an agent is told to be lives in
  # persona, principles and communication_style, so all three come back in full.
  class AgentResource < BaseResource
    typelize_from Agent

    attributes :id, :name, :title, :icon, :persona, :principles, :communication_style

    attribute(:source) { |agent| agent.source.to_s }

    typelize :string
    attribute(:scope, &:scope_type)

    attributes :current_version_number
  end
end
