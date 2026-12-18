# frozen_string_literal: true

module InternalTools
  class BoardGetTaskRuns < Base
    tool do
      display_name "Board Get Task Runs"
      description "List every workflow run of a task, newest first, one page at a time. Each run has " \
                  "the workflow, state, start and end, duration, cost and error, and the step runs " \
                  "inside it (in order) with name, state, retries, error and the id of the step's " \
                  "session, which session_log and session_log_full read. Takes a task number; " \
                  "without one it reads the task this run is attached to. Scoped to this session's " \
                  "own project."
      tags :board_supervision
      read_only
      param :task_number, type: :integer, description: Tools::TaskLookup::TASK_NUMBER_PARAM
      param :task_id, type: :integer, description: Tools::TaskLookup::TASK_ID_PARAM
      param :limit, type: :integer, description: "Runs per page (default 20, cap 100)."
      param :offset, type: :integer, description: "Runs to skip (default 0)."
    end

    DEFAULT_LIMIT = 20
    MAX_LIMIT = 100

    def execute
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      task = find_task(project.board_tasks, default_id: workflow_run&.board_task_id)
      return error(task_not_found) unless task

      limit = (params[:limit].present? ? params[:limit].to_i : DEFAULT_LIMIT).clamp(1, MAX_LIMIT)
      offset = [ params[:offset].to_i, 0 ].max
      runs = task.workflow_runs.with_total_cost_cents
                 .includes(:workflow, step_runs: %i[step terminal_session])
                 .order(created_at: :desc, id: :desc).offset(offset).limit(limit + 1).to_a
      has_more = runs.size > limit

      success({ task_id: task.id, task_number: task.number, count: [ runs.size, limit ].min, offset: offset,
                limit: limit, has_more: has_more, next_offset: has_more ? offset + limit : nil,
                runs: runs.first(limit).map { |run| run_row(run) } }.to_json)
    end

    private

    def run_row(run)
      steps = run.step_runs.sort_by { |step_run| [ step_run.created_at, step_run.id ] }
      {
        id: run.id,
        workflow_id: run.workflow_id,
        workflow_name: run.workflow&.name,
        state: run.displayed_state,
        mode: run.mode,
        started_at: run.started_at,
        completed_at: run.completed_at,
        duration_seconds: run.execution_seconds,
        cost_cents: run.total_cost_cents.to_i,
        failure_reason: run.failure_reason,
        error: steps.find { |step_run| step_run.error_message.present? }&.error_message&.truncate(500),
        step_runs: steps.map { |step_run| step_row(step_run) }
      }
    end

    def step_row(step_run)
      {
        name: step_run.step&.name,
        state: step_run.state,
        retries: step_run.retry_count,
        started_at: step_run.started_at,
        completed_at: step_run.completed_at,
        duration_seconds: step_run.execution_seconds,
        error: step_run.error_message&.truncate(500),
        session_id: step_run.terminal_session_id
      }
    end
  end
end
