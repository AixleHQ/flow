# frozen_string_literal: true

# A person or team a comment @mentions, and whether they have answered.
class TaskCommentMentionResource < ApplicationResource
  attributes :id, :user_id, :resolved_at

  typelize "'user' | 'team'"
  attribute :kind do |mention|
    mention.team? ? "team" : "user"
  end

  typelize "number | null"
  attribute :team_id, &:project_team_id

  typelize :string
  attribute :name do |mention|
    mention.label || User::DELETED_DISPLAY_NAME
  end

  typelize "string | null"
  attribute :resolved_by_name, &:answered_by_name
end
