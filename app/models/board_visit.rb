# frozen_string_literal: true

# The last time a person opened a board: /board without a key and a Column map
# node open the latest one.
class BoardVisit < ApplicationRecord
  belongs_to :user
  belongs_to :board

  def self.record!(user, board)
    upsert({ user_id: user.id, board_id: board.id, visited_at: Time.current }, unique_by: %i[user_id board_id])
  end

  # The board of `boards` that `user` opened last, else nil.
  def self.latest_board(user, boards)
    return nil unless user

    boards.joins(:board_visits).where(board_visits: { user_id: user.id })
          .reorder("board_visits.visited_at DESC").first
  end
end
