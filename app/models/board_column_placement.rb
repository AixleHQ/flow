# frozen_string_literal: true

# A column's place on a board. The composite foreign keys refuse a placement
# that joins a board and a column of different projects.
class BoardColumnPlacement < ApplicationRecord
  belongs_to :project
  belongs_to :board, inverse_of: :board_column_placements
  belongs_to :board_column, inverse_of: :board_column_placements

  validates :position, presence: true
  validate :same_project

  before_validation :inherit_project
  before_validation :assign_next_position, on: :create
  after_create { Board.detach_presets(board_id) }
  after_commit :refresh_board

  private

  def inherit_project
    self.project_id ||= board&.project_id
  end

  def assign_next_position
    self.position ||= board.board_column_placements.maximum(:position).to_i + 1 if board
  end

  def same_project
    return if board.nil? || board_column.nil?
    return if board.project_id == project_id && board_column.project_id == project_id

    errors.add(:board_column, "must belong to the board's project")
  end

  def refresh_board
    BoardRefresh.request_board(board) if board && !board.destroyed?
  end
end
