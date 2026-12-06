# frozen_string_literal: true

module InternalTools
  class BoardGetTask < Base
    include Concerns::PageTaskAccess

    tool do
      display_name "Board Get Task"
      description "Return full details for a board task, by task_id or by task_number (the #N people see " \
                  "on the board). Defaults to the workflow's bound board task when both are omitted."
      tags :board
      input_schema({
        type: "object",
        required: [],
        properties: {
          task_id: {
            type: "integer",
            description: TASK_ID_PARAM
          },
          task_number: {
            type: "integer",
            description: TASK_NUMBER_PARAM
          }
        }
      })
    end

    def execute
      if session&.page_agent?
        task, refusal = page_agent_task(:read)
        return error(refusal) unless task
      else
        require_workflow_context!
        board = BoardContextResolver.resolve(session)
        return error("No board available in current context") unless board
        task = find_task(board.board_tasks.includes(:workflow_runs, :gates), default_id: workflow_run&.board_task_id)
        return error(task_not_found) unless task
      end

      success(BoardTaskResource.new(task, params: { snake_keys: true }).to_h.to_json)
    end
  end
end
