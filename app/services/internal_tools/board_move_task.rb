# frozen_string_literal: true

module InternalTools
  class BoardMoveTask < Base
    include Concerns::PageTaskAccess
    include Concerns::ColumnWorkflowStatus

    tool do
      display_name "Board Move Task"
      description "Move a task to another column of the project by name, optionally to a position within it " \
                  "(0 = top). Without a position the task goes to the bottom of the column."
      tags :board
      input_schema({
        type: "object",
        required: %w[column_name],
        properties: {
          board: {
            type: "string",
            description: BOARD_PARAM
          },
          task_id: {
            type: "integer",
            description: TASK_ID_PARAM
          },
          task_number: {
            type: "integer",
            description: TASK_NUMBER_PARAM
          },
          column_name: {
            type: "string",
            description: "Destination column name"
          },
          position: {
            type: "integer",
            minimum: 0,
            description: "Optional 0-based position within the destination column (0 = top). " \
                         "Omit it to put the task at the bottom."
          }
        }
      })
    end

    def execute
      if session&.page_agent?
        task, refusal = page_agent_task
        return error(refusal) unless task

        project = task.project
      else
        require_workflow_context!
        project = BoardContextResolver.project(session)
        return error("No project in the current context") unless project

        task = find_task(project.board_tasks)
        return error(task_not_found) unless task
      end

      target_column = project.board_columns.named(params[:column_name]).first if params[:column_name].present?
      return error("Column '#{params[:column_name]}' not found in this project") unless target_column

      board_resolver(project).check_column!(named_board(project), target_column)

      position = params[:position]
      return error("position must be a non-negative integer") unless position.nil? || (position.is_a?(Integer) && position >= 0)

      actor = session_user
      return error("Cannot determine the acting user") unless actor

      from_column = task.board_column
      last_trigger_id = last_column_trigger_id(task)
      draft_test = draft_test_run?
      TaskService.move(
        task: task,
        to_column: target_column,
        position: position,
        actor: actor,
        actor_type: :agent,
        workflow_run: workflow_run,
        start_column_workflow: !draft_test
      )

      result = {
        id: task.id,
        number: task.number,
        title: task.title,
        from_column: from_column.name,
        to_column: target_column.name,
        position: task.position
      }
      if from_column.id != target_column.id
        column_workflow = column_workflow_status(task, target_column, draft_test, after_event_id: last_trigger_id)
        result[:column_workflow] = column_workflow if column_workflow
      end
      success(result.to_json)
    end
  end
end
