# frozen_string_literal: true

module ToolOutputs
  # A file attached to a board task, as get_board_task lists it under `assets`.
  class TaskAssetRowResource < BaseResource
    typelize_from TaskAsset

    attributes :id, :name

    typelize "number | null"
    attribute(:size) { |asset| asset.file&.size }

    typelize "string | null"
    attribute(:content_type) { |asset| asset.file&.mime_type }

    attributes :tags, :author_type, :created_at
  end
end
