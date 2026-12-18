# frozen_string_literal: true

module PersonalTools
  class ListBoardFields < Base
    tool do
      display_name "List Board Fields"
      description "List the fields a project defines for its tasks besides the built-in ones: key, " \
                  "label, type (text, number, date, enum), the choices of an enum, and what the field is for. " \
                  "Tasks carry the values under `fields`, keyed by field key."
      audience :user
      tags :board
      read_only
      param :project_id, type: :integer, description: "Project id (from list_projects).", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::Board::FieldsPolicy, project: project)
      require_a_board!(project)

      success(project_id: project.id, fields: project.board_fields.map { |field| payload(field) })
    rescue Boards::Error => e
      error(e.message)
    end

    private

    def payload(field) = BoardFieldResource.new(field, params: { snake_keys: true }).to_h
  end
end
