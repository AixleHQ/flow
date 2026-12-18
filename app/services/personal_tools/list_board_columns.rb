# frozen_string_literal: true

module PersonalTools
  class ListBoardColumns < Base
    tool do
      display_name "List Board Columns"
      description "List a project's columns, with the ids to target when creating or moving tasks. With a board, " \
                  "that board's columns in its order; without one, every column of the project in project " \
                  "order. Each column names the boards it is on under `boards`."
      audience :user
      tags :board
      read_only
      param :project_id, type: :integer, description: "Project id (from list_projects).", required: true
      param :board, type: :string, description: BOARD_PARAM
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: board_columns_policy, project: project)
      require_a_board!(project)
      board = board_resolver(project).find(params[:board])

      columns = board ? board.ordered_columns : project.board_columns.in_project_order
      columns = columns.with_first_position if board.nil? && project.boards.one?
      rows = columns.preload(:boards).map do |c|
        { id: c.id, name: c.name, position: c.has_attribute?(:board_position) ? c.board_position : nil,
          purpose: c.purpose,
          boards: c.boards.map(&:key) }
      end
      success({ project_id: project.id, board: board&.key, columns: rows }.compact)
    rescue Boards::Error => e
      error(e.message)
    end

    private

    def board_columns_policy = Web::Company::Projects::Board::ColumnsPolicy
  end
end
