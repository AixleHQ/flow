# frozen_string_literal: true

module Boards
  # A task's path through the project's columns, newest step first, for the
  # task's Journey tab. The oldest step is the column the task was created in:
  # the first move's from-column, or its current column when it never moved.
  # A step into a column deleted since reads as a null column.
  module Journey
    module_function

    def for(task)
      moves = task.column_transitions.includes(:actor, workflow_run: :workflow).order(created_at: :desc, id: :desc).to_a
      first_id = moves.empty? ? task.board_column_id : moves.last.from_column_id
      columns = BoardColumn.where(id: moves.map(&:to_column_id) + [ first_id ]).preload(:boards).index_by(&:id)

      steps = moves.map do |move|
        { column: column_entry(columns[move.to_column_id]), at: move.created_at, created: false,
          actor_type: move.actor_type.to_s, actor_name: actor_name(move), workflow_run: run_entry(move.workflow_run) }
      end
      steps << { column: column_entry(columns[first_id]), at: task.created_at, created: true,
                 actor_type: nil, actor_name: nil, workflow_run: nil }
    end

    def column_entry(column)
      return nil unless column

      { id: column.id, name: column.name, boards: column.boards.map { |board| { key: board.key, name: board.name } } }
    end

    def actor_name(move)
      return move.actor.name if move.actor

      move.workflow_run&.workflow&.name
    end

    def run_entry(run)
      run && { id: run.id, workflow_name: run.workflow&.name }
    end
  end
end
