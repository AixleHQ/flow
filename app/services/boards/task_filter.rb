# frozen_string_literal: true

module Boards
  # Narrows a project's tasks by a saved view's filters. `board_ids` and
  # `no_board` together mean "on any of these boards, or on none".
  module TaskFilter
    module_function

    def apply(scope, project:, filters:)
      filters = filters.to_h.with_indifferent_access
      scope = by_boards(scope, project, filters)
      scope = scope.where(board_column_id: Array(filters[:column_ids]).map(&:to_i)) if filters[:column_ids].present?
      { assignee_id: :assignee_id, assignee_team_id: :assignee_team_id, epic_id: :parent_task_id,
        task_type: :task_type, priority: :priority }.each do |key, column|
        scope = scope.where(column => filters[key]) if filters[key].present?
      end
      scope = search(scope, filters[:search]) if filters[:search].present?
      BoardFields::Filter.apply(scope, project: project, conditions: filters[:fields].presence)
    end

    def by_boards(scope, project, filters)
      ids = Array(filters[:board_ids]).map(&:to_i)
      no_board = ActiveModel::Type::Boolean.new.cast(filters[:no_board])
      return scope if ids.empty? && !no_board

      placements = BoardColumnPlacement.where(project_id: project.id)
      conditions = []
      conditions << scope.where(board_column_id: placements.where(board_id: ids).select(:board_column_id)) if ids.any?
      conditions << scope.where.not(board_column_id: placements.select(:board_column_id)) if no_board
      conditions.reduce(:or)
    end

    def search(scope, text)
      number = text.to_s.strip.delete_prefix("#")
      return scope.where(number: number.to_i) if number.match?(/\A\d+\z/)

      scope.where("board_tasks.title ILIKE ?", "%#{BoardTask.sanitize_sql_like(text.to_s.strip)}%")
    end
  end
end
