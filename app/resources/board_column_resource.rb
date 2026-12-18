# frozen_string_literal: true

class BoardColumnResource < ApplicationResource
  attributes :id, :name

  # The column's place on the board it was read through (Board#ordered_columns);
  # null when read as one of the project's columns, which has no single place.
  typelize "number | null"
  attribute :position do |column|
    column.board_position
  end

  attributes :purpose, :created_at, :updated_at

  # Active tasks in the column. Served from `with_tasks_count` when the caller
  # selected it (the board page and the Column map, which need a count per column
  # and must not pay an N+1 for it); a lone column falls back to counting itself.
  typelize :number
  attribute :tasks_count do |column|
    column.has_attribute?(:tasks_count) ? column[:tasks_count].to_i : column.board_tasks.active.count
  end

  # A list caller preloads `boards`.
  typelize "Array<{ key: string; name: string }>"
  attribute :boards do |column|
    column.boards.map { |board| { key: board.key, name: board.name } }
  end

  typelize "{ id: number; workflowId: number; workflowName: string | null; triggerMode: \"auto\" | \"manual\"; cooldownSeconds: number } | null"
  attribute :workflow_binding do |column|
    binding = column.column_workflow_binding
    if binding
      {
        id: binding.id,
        workflow_id: binding.workflow_id,
        workflow_name: binding.workflow&.name,
        trigger_mode: binding.trigger_mode,
        cooldown_seconds: binding.cooldown_seconds
      }
    end
  end
end
