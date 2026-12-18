# frozen_string_literal: true

module PersonalTools
  class UpdateBoardField < Base
    tool do
      display_name "Update Board Field"
      description "Change a project field's label, description or enum choices. The key never changes, and the " \
                  "type only while no task holds a value. A choice taken out of an enum is cleared from the " \
                  "tasks that held it."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :field_id, type: :integer, description: "Field id (from list_board_fields).", required: true
      param :label, type: :string, description: "New label."
      param :field_type, type: :string, description: "New type.", enum: BoardField::TYPES
      param :options, type: :array, description: "The whole list of enum choices.", items: { type: "string" }
      param :description, type: :string, description: "New description."
    end

    ATTRS = %w[label field_type options description].freeze

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::Board::FieldsPolicy, project: project)
      field = project.board_fields.find_by(id: params[:field_id])
      return error("Field #{params[:field_id]} not found in this project") unless field

      attrs = params.slice(*ATTRS).reject { |_, v| v.nil? }
      return error("No fields to update") if attrs.empty?
      return error("Failed to update field: #{field.errors.full_messages.to_sentence}") unless field.update(attrs)

      success(BoardFieldResource.new(field, params: { snake_keys: true }).to_h.merge(updated_fields: attrs.keys))
    end
  end
end
