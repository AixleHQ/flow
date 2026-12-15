# frozen_string_literal: true

module PersonalTools
  class DeleteBoardField < Base
    tool do
      display_name "Delete Board Field"
      description "Delete a board field and clear its value from every task of the board. Cannot be undone."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :field_id, type: :integer, description: "Field id (from list_board_fields).", required: true
    end

    def execute
      project = find_project!
      authorize!(project.board, :destroy?, policy: Web::Company::Projects::Board::FieldsPolicy, project: project)
      field = project.board&.board_fields&.find_by(id: params[:field_id])
      return error("Field not found on this board") unless field

      cleared = field.tasks_with_value.count
      field.destroy!
      success(deleted_field_id: field.id, key: field.key, cleared_task_values: cleared)
    end
  end
end
