# frozen_string_literal: true

module ToolOutputs
  class AssetRowResource < BaseResource
    typelize_from Asset

    attributes :id, :name, :updated_at
  end
end
