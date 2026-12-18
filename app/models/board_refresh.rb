# frozen_string_literal: true

# One refresh broadcast per board, and one per project tasks stream, per unit of
# work (docs/design/multi-boards.md, realtime). A task move used to refresh its
# board twice and a bulk action once per task, and every viewer reloaded each
# time. Inside a request, job or other executor run the requests are collected
# and flushed once at the end; outside one (a console, a direct test) they are
# flushed at once.
#
# A column can sit on several boards, so a change to a column or a task in it
# refreshes every board that holds the column.
module BoardRefresh
  module_function

  # Every board that holds each column, and the project tasks stream. Takes
  # columns or column ids; nil is skipped.
  def request_columns(*columns)
    ids = columns.flatten.compact.map { |column| column.is_a?(BoardColumn) ? column.id : column }
    return if ids.empty?

    pending[:column_ids].merge(ids)
    flush! unless Rails.application.executor.active?
  end

  # A board, or board ids, and the project tasks stream.
  def request_board(*boards)
    ids = boards.flatten.compact.filter_map { |board| board.is_a?(Board) ? (board.id if board.persisted?) : board }
    return if ids.empty?

    pending[:board_ids].merge(ids)
    flush! unless Rails.application.executor.active?
  end

  def request_project(project)
    return unless project&.persisted?

    pending[:project_ids] << project.id
    flush! unless Rails.application.executor.active?
  end

  # The project tasks stream: the Column map and the Tasks list.
  def broadcast_project(project_id)
    InertiaCable.broadcast([ Project.new(id: project_id), :tasks ], { type: "refresh" })
  end

  def flush!
    return if pending.each_value.all?(&:empty?)

    requests = pending.transform_values(&:dup)
    pending.each_value(&:clear)

    placements = BoardColumnPlacement.where(board_column_id: requests[:column_ids].to_a)
    board_ids = requests[:board_ids] | placements.pluck(:board_id) |
                Board.where(project_id: requests[:project_ids].to_a).pluck(:id)
    project_ids = requests[:project_ids] | BoardColumn.where(id: requests[:column_ids].to_a).distinct.pluck(:project_id) |
                  Board.where(id: requests[:board_ids].to_a).distinct.pluck(:project_id)

    refresh_boards(board_ids.to_a)
    project_ids.each { |project_id| broadcast_project(project_id) }
  end

  # Neither `touch` nor a Hash `update_all`: both bump lock_version, and a
  # board's version must change only when its settings do, or every task move
  # would make an open Board settings dialog fail with "changed since you loaded it".
  def refresh_boards(ids)
    return if ids.empty?

    Board.where(id: ids).update_all([ "updated_at = ?", Time.current ])
    Board.where(id: ids).find_each { |board| board.broadcast_refresh_to(board) }
  rescue ActiveRecord::ActiveRecordError => e
    Rails.logger.warn("[BoardRefresh] boards #{ids.inspect} not refreshed: #{e.class}: #{e.message}")
  end

  def pending
    ActiveSupport::IsolatedExecutionState[:board_refresh_pending] ||=
      { column_ids: Set.new, board_ids: Set.new, project_ids: Set.new }
  end
end
