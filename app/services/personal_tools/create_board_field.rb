# frozen_string_literal: true

module PersonalTools
  class CreateBoardField < Base
    tool do
      display_name "Create Board Field"
      description "Add a field to a project's board, which every task of the board can then hold a value for. " \
                  "Types: text, number, date (YYYY-MM-DD) and enum (one of `options`). The key, which tasks " \
                  "and tools name the field by, is derived from the label unless given, and never changes."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :label, type: :string, description: "What people see, e.g. \"Start date\".", required: true
      param :field_type, type: :string, description: "The kind of value.", enum: BoardField::TYPES, required: true
      param :key, type: :string,
            description: "Lowercase letters, digits and _, starting with a letter (e.g. start_date). " \
                         "Derived from the label when left out."
      param :options, type: :array, description: "The choices of an enum field.", items: { type: "string" }
      param :description, type: :string, description: "What the field is for, shown to people and agents."
    end

    def execute
      project = find_project!
      authorize!(project.board, :create?, policy: Web::Company::Projects::Board::FieldsPolicy, project: project)
      board = project.board
      return error("This project has no board — create one with setup_board") unless board

      field = board.board_fields.build(params.slice(:label, :field_type, :key, :options, :description).compact)
      return error("Failed to create field: #{field.errors.full_messages.to_sentence}") unless field.save

      success(BoardFieldResource.new(field, params: { snake_keys: true }).to_h)
    end
  end
end
