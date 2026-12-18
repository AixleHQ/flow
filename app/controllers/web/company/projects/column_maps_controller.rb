# frozen_string_literal: true

class Web::Company::Projects::ColumnMapsController < Web::Company::Projects::ApplicationController
  def show
    render inertia: "Projects/Board/ColumnMapPage", props: {
      columns: -> {
        current_project.board_columns.in_project_order.with_tasks_count
                       .preload(:boards, column_workflow_binding: :workflow)
                       .map { |column| BoardColumnResource.new(column).to_h }
      },
      boards: -> { map_boards },
      recent_board_keys: -> { recent_board_keys },
      moves_windows: Boards::Moves::WINDOWS,
      moves_window: Boards::Moves::DEFAULT_WINDOW,
      cable_stream: -> { inertia_cable_stream(current_project, :tasks) }
    }
  end

  private

  def map_boards
    counts = current_project.board_tasks.active.group(:board_column_id).count
    current_project.boards.includes(:board_column_placements).map do |board|
      column_ids = board.board_column_placements.map(&:board_column_id)
      { id: board.id, key: board.key, name: board.name, column_ids: column_ids,
        tasks_count: column_ids.sum { |id| counts.fetch(id, 0) } }
    end
  end

  def recent_board_keys
    current_project.boards.joins(:board_visits).where(board_visits: { user_id: current_user.id })
                   .order("board_visits.visited_at DESC").pluck(:key)
  end
end
