# frozen_string_literal: true

module InternalTools
  class BoardGetBoardInfo < Base
    tool do
      display_name "Board Get Board Info"
      description "Return the current project's boards (key, name and columns in board order), every column of " \
                  "the project (id, name, purpose and the keys of the boards that show it), the columns on no " \
                  "board, and the fields its tasks carry (key, label, type, choices)."
      tags :board
      input_schema({
        type: "object",
        required: [],
        properties: {}
      })
    end

    def execute
      require_workflow_context!
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      columns = project.board_columns.in_project_order.preload(:boards).map do |column|
        { id: column.id, name: column.name, purpose: column.purpose, boards: column.boards.map(&:key) }
      end
      success({
        boards: project.boards.map { |board| { key: board.key, name: board.name, columns: board.ordered_columns.map(&:name) } },
        columns: columns,
        not_on_any_board: columns.select { |column| column[:boards].empty? }.pluck(:name),
        fields: project.board_fields.map { |field| BoardFieldResource.new(field, params: { snake_keys: true }).to_h }
      }.to_json)
    end
  end
end
