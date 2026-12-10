# frozen_string_literal: true

module ToolOutputs
  class BoardColumnRowResource < BaseResource
    typelize_from BoardColumn

    attributes :id, :name, :position, :purpose
  end
end
