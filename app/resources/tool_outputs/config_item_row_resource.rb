# frozen_string_literal: true

module ToolOutputs
  # One row of list_config_items. A secret's value comes back masked.
  class ConfigItemRowResource < BaseResource
    typelize_from ConfigItem

    attributes :id, :name, :item_type

    typelize "string | null"
    attribute(:value, &:display_value)

    attributes :description
  end
end
