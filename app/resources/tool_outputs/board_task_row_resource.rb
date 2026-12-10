# frozen_string_literal: true

module ToolOutputs
  # One row of list_board_tasks. The column and the assignee must be preloaded.
  class BoardTaskRowResource < BaseResource
    typelize_from BoardTask

    attributes :id, :number, :title, :task_type, :priority

    typelize "string | null"
    attribute(:column) { |task| task.board_column&.name }

    typelize :number
    attribute(:column_id, &:board_column_id)

    typelize "string | null"
    attribute(:assignee) { |task| task.assignee&.name }

    attributes :assignee_id, :tags

    typelize :boolean
    attribute(:archived, &:archived?)
  end
end
