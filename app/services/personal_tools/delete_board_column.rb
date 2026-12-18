# frozen_string_literal: true

module PersonalTools
  class DeleteBoardColumn < Base
    tool do
      display_name "Delete Board Column"
      description "Delete a column from the project, and so from every board that shows it. Refused while the " \
                  "column holds any task, archived ones included: move them to another column first. Tasks " \
                  "are never moved for you."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :column_id, type: :integer, description: "Column id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :destroy?, policy: Web::Company::Projects::Board::ColumnsPolicy, project: project)
      column = board_resolver(project).column_by_id(params[:column_id])
      return error("Column #{params[:column_id]} not found in this project") unless column

      Boards::Columns.destroy!(column)
      success(deleted_column_id: column.id, name: column.name)
    rescue Boards::Error => e
      error(e.message)
    end
  end
end
