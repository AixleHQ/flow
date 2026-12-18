# frozen_string_literal: true

module PersonalTools
  class CreateBoardColumn < Base
    tool do
      display_name "Create Board Column"
      description "Add a column to a board of a project. Column names are unique in the project. " \
                  "A given position inserts there, pushing the columns at and after it one " \
                  "place right; omitting it appends."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :board, type: :string, description: REQUIRED_BOARD_PARAM
      param :name, type: :string, description: "Column name.", required: true
      param :purpose, type: :string, description: "What the column represents."
      param :position, type: :integer, description: "Insert position on the board; appended if omitted."
    end

    def execute
      project = find_project!
      authorize!(project, :create?, policy: Web::Company::Projects::Board::ColumnsPolicy, project: project)
      board = board_resolver(project).require!(params[:board])

      column = Boards::Columns.create!(board: board, name: params[:name], purpose: params[:purpose],
                                       position: params[:position]&.to_i)
      success(id: column.id, name: column.name, board: board.key,
              position: board.board_column_placements.find_by(board_column_id: column.id).position)
    rescue Boards::Error => e
      error(e.message)
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to create column: #{e.message}")
    end
  end
end
