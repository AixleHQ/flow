# frozen_string_literal: true

module ToolOutputs
  class MCPServerRowResource < BaseResource
    typelize_from MCPServer

    attributes :id, :name, :kind, :transport, :enabled
  end
end
