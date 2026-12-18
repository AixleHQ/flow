# frozen_string_literal: true

module PersonalTools
  class ReorderBoardColumns < Base
    tool do
      display_name "Reorder Board Columns"
      description "Set the column order of a board by passing its column ids in the desired order."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :board, type: :string, description: REQUIRED_BOARD_PARAM
      param :column_ids, type: :array, description: "Column ids in new order.", required: true, items: { type: "integer" }
    end

    def execute
      project = find_project!
      authorize!(project, :reorder?, policy: Web::Company::Projects::Board::ColumnsPolicy, project: project)
      board = board_resolver(project).require!(params[:board])

      ids = params[:column_ids]
      return error("column_ids must be a non-empty array") unless ids.is_a?(Array) && ids.any?

      unknown = ids.map(&:to_i) - board.ordered_column_ids
      return error("Columns not on board #{board.key}: #{unknown.join(', ')}") if unknown.any?

      board.reorder_columns!(ids)
      success(board: board.key, new_order: ids)
    rescue Boards::Error => e
      error(e.message)
    end
  end
end
