# frozen_string_literal: true

class BoardViewPresetResource < ApplicationResource
  # The filters are stored with the saved-view keys (contract: saved_view_filters),
  # and `fields` is keyed by task field key, which must reach the client verbatim.
  preserve_keys :filters

  attributes :id, :name, :shared, :user_id, :created_at

  typelize "Record<string, unknown>"
  attribute :filters do |preset|
    preset.filters
  end
end
