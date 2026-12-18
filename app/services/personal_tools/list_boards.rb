# frozen_string_literal: true

module PersonalTools
  class ListBoards < Base
    tool do
      display_name "List Boards"
      description "List a project's boards with their keys, versions and columns. Each board lists its " \
                  "columns in board order, and the columns on no board come last. A board is a view over the project's columns; tasks and " \
                  "columns belong to the project. Pass a board's key as `board` to the other board tools."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id (from list_projects).", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :show?, policy: Web::Company::Projects::BoardsPolicy, project: project)
      boards = project.boards.in_order.to_a
      placed = BoardColumnPlacement.where(project_id: project.id).distinct.pluck(:board_column_id)

      success(
        boards: boards.map { |board| BoardPayload.for(board) },
        not_on_any_board: project.board_columns.where.not(id: placed).order(:name).map { |c| { id: c.id, name: c.name } }
      )
    end
  end
end
