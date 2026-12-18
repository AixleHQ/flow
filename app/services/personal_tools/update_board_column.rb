# frozen_string_literal: true

module PersonalTools
  class UpdateBoardColumn < Base
    tool do
      display_name "Update Board Column"
      description "Update a column's name or purpose, on every board that shows it. Column names are unique " \
                  "in the project."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :column_id, type: :integer, description: "Column id.", required: true
      param :name, type: :string, description: "New name."
      param :purpose, type: :string, description: "New purpose."
    end

    ATTRS = %w[name purpose].freeze

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::Board::ColumnsPolicy, project: project)
      column = board_resolver(project).column_by_id(params[:column_id])
      return error("Column #{params[:column_id]} not found in this project") unless column

      attrs = params.slice(*ATTRS).reject { |_, v| v.nil? }
      return error("No fields to update") if attrs.empty?

      column.purpose = attrs["purpose"] if attrs.key?("purpose")
      attrs.key?("name") ? Boards::Columns.rename!(column, attrs["name"]) : column.save!
      success(id: column.id, name: column.name, updated_fields: attrs.keys)
    rescue Boards::Error => e
      error(e.message)
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to update column: #{e.message}")
    end
  end
end
