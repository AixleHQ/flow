# frozen_string_literal: true

module ToolOutputs
  class SubStepResource < BaseResource
    typelize_from SubStep

    attributes :id, :name, :position, :required, :instructions
  end
end
