# frozen_string_literal: true

module ToolOutputs
  # One comment of list_board_comments. The author must be preloaded.
  class TaskCommentRowResource < BaseResource
    typelize_from TaskComment

    attributes :id, :body

    typelize "string | null"
    attribute(:author) { |comment| comment.author&.name }

    attributes :author_type, :tags, :created_at
  end
end
