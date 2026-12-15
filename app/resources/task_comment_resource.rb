# frozen_string_literal: true

class TaskCommentResource < ApplicationResource
  attributes :id, :body, :author_id, :author_type, :tags, :created_at, :parent_id

  typelize :string?
  attribute :author_name do |comment|
    comment.author&.name || User::DELETED_DISPLAY_NAME
  end

  many :mentions, resource: TaskCommentMentionResource
end
