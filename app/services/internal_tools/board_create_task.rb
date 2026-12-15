# frozen_string_literal: true

module InternalTools
  class BoardCreateTask < Base
    tool do
      display_name "Board Create Task"
      description "Create a new board task in the current board, optionally targeting a specific column."
      tags :board
      input_schema({
        type: "object",
        required: %w[title],
        properties: {
          tags: {
            type: "array",
            items: {
              type: "string"
            },
            description: "Optional task tags"
          },
          title: {
            type: "string",
            description: "Task title"
          },
          task_type: {
            type: "string",
            description: "Task type"
          },
          column_name: {
            type: "string",
            description: "Target column name. Defaults to the first column."
          },
          assignee_id: {
            type: "integer",
            description: "Optional user ID to assign the task to — must be a project member (see board_list_members)"
          },
          assignee_team_id: {
            type: "integer",
            description: "Optional team ID to assign the task to instead (see board_list_members): each run of the " \
                         "task goes to the member the team's strategy picks."
          },
          description: {
            type: "string",
            description: "Task description"
          },
          fields: {
            type: "object",
            description: BoardFields::Docs::WRITE_PARAM
          }
        }
      })
    end

    def execute
      require_workflow_context!
      board = BoardContextResolver.resolve(session)
      return error("No board available in current context") unless board

      column = if params[:column_name].present?
                 board.board_columns.find_by(name: params[:column_name])
      else
                 board.board_columns.order(:position).first
      end
      return error("Column '#{params[:column_name]}' not found") unless column

      draft_test = draft_test_run?
      task = TaskService.create(
        board: board,
        params: {
          board_column: column,
          title: params[:title],
          description: params[:description],
          task_type: params[:task_type] || :not_specified,
          assignee_id: params[:assignee_id].presence,
          assignee_team_id: params[:assignee_team_id].presence,
          tags: params[:tags] || [],
          fields: params[:fields]
        },
        actor: session_user, actor_type: :agent, agent_name: agent_label,
        start_column_workflow: !draft_test
      )
      return error(task.errors.full_messages.to_sentence.presence || "Failed to create task") unless task.persisted?

      result = {
        id: task.id,
        number: task.number,
        title: task.title,
        column: column.name,
        assignee_id: task.assignee_id,
        assignee_team_id: task.assignee_team_id,
        position: task.position,
        fields: task.field_values
      }
      column_workflow = column_workflow_status(task, column, draft_test)
      result[:column_workflow] = column_workflow if column_workflow
      success(result.to_json)
    rescue ActiveRecord::RecordInvalid => e
      # An assignee who can't reach the project is the realistic case here, and
      # the step should read the reason rather than die on the exception.
      error(e.record.errors.full_messages.to_sentence.presence || e.message)
    end

    private

    def column_workflow_status(task, column, draft_test)
      return unless column.column_workflow_binding&.trigger_mode&.to_sym == :auto
      return "not started: this is a test run of a workflow draft" if draft_test
      return if task.workflow_runs.exists?

      event = TriggerEvent.where(board_task: task, event_type: TriggerEngine::COLUMN_EVENT_TYPE).order(:id).last
      return "not started: the column's workflow was not triggered" if event.nil?
      return "not started: no one to run it: #{no_run_owner_reason(task)}" if event.actor.nil?
      # A launch that raised goes back to the outbox, and OutboxRelay starts the run later.
      return "has not started a run yet: it will be retried in the background" if event.relay_state != "dispatched"

      reason = event.trigger_dispatches.order(:id).last&.detail.to_h["reason"]
      "not started: #{reason.presence || "the column's workflow did not start a run"}"
    end

    def no_run_owner_reason(task)
      return "the session has no user and the task's assignee cannot run workflows" if task.assignee.present?

      "the session has no user and the task has no assignee who can run workflows"
    end
  end
end
