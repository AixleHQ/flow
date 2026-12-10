# frozen_string_literal: true

module PersonalTools
  class ListBoardColumns < Base
    tool do
      display_name "List Board Columns"
      description "List the columns of a project's board, with ids/positions to target when creating or moving tasks."
      audience :user
      tags :board
      read_only
      returns project_id: :integer, columns: [ "ToolOutputs::BoardColumnRowResource" ]
      param :project_id, type: :integer, description: "Project id (from list_projects).", required: true
    end

    def execute
      project = find_project!
      authorize!(project.board, :index?, policy: board_columns_policy, project: project)
      board = project.board
      return error("This project has no board — create one with setup_board") unless board

      success(project_id: project.id,
              columns: ToolOutputs::BoardColumnRowResource.new(board.board_columns.order(:position).to_a).to_h)
    end

    private

    def board_columns_policy = Web::Company::Projects::Board::ColumnsPolicy
  end
end
