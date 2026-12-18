# frozen_string_literal: true

module PersonalTools
  class DeleteBoard < Base
    tool do
      display_name "Delete Board"
      description "Delete a board: the grouping only. Its columns and tasks stay in the project; columns on no " \
                  "other board are then on no board. The last board of a project cannot be deleted."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id (from list_projects).", required: true
      param :board, type: :string, description: "Board key (from list_boards).", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :destroy?, policy: Web::Company::Projects::BoardsPolicy, project: project)
      board = board_resolver(project).require!(params[:board])
      orphaned = Boards::Destroy.orphaned_columns(board).map(&:name)
      Boards::Destroy.new(board, actor: user, actor_type: :human).call
      success(deleted: board.key, columns_on_no_board: orphaned)
    rescue Boards::Error => e
      error(e.message)
    end
  end
end
