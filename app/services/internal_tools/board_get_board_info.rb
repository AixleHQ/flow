# frozen_string_literal: true

module InternalTools
  class BoardGetBoardInfo < Base
    tool do
      display_name "Board Get Board Info"
      description "Return the current board with its columns and the fields its tasks carry (key, label, type, " \
                  "choices), for the active workflow task."
      tags :board
      input_schema({
        type: "object",
        required: [],
        properties: {}
      })
    end

    def execute
      require_workflow_context!
      board = BoardContextResolver.resolve(session)
      return error("No board available in current context") unless board

      result = BoardResource.new(board, params: { include_columns: true, snake_keys: true }).to_h
      result["fields"] = board.board_fields.map { |field| BoardFieldResource.new(field, params: { snake_keys: true }).to_h }
      success(result.to_json)
    end
  end
end
