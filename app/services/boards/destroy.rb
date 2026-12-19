# frozen_string_literal: true

module Boards
  # Deletes a board: the grouping only. Its placements and visits go with it;
  # columns and tasks stay in the project. The project row is locked so two
  # deletes at once cannot leave the project with no board.
  class Destroy
    def initialize(board, actor: nil, actor_type: :human)
      @board = board
      @actor = actor
      @actor_type = actor_type
    end

    def call
      project = @board.project
      Board.transaction(requires_new: true) do
        project.lock!
        raise LastBoard if project.boards.where.not(id: @board.id).none?

        BoardActivity.create!(project: project, event_type: "board_deleted", actor: @actor, actor_type: @actor_type,
                              metadata: { board_id: @board.id, name: @board.name, key: @board.key })
        @board.destroy!
      end
      @board.broadcast_refresh_to(@board)
      BoardRefresh.request_project(project)
      @board
    end

    # The board's columns that sit on no other board: they leave every board
    # with it, and the confirm names them.
    def self.orphaned_columns(board)
      others = BoardColumnPlacement.where(project_id: board.project_id).where.not(board_id: board.id)
                                   .select(:board_column_id)
      board.ordered_columns.where.not(id: others)
    end
  end
end
