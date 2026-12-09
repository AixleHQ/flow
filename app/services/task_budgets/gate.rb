# frozen_string_literal: true

module TaskBudgets
  # The launch check (docs/design/task-budgets.md §3.3): is a limit that covers a run
  # of `workflow` used up? It counts every run of the task, unfinished ones too, and
  # never reads the stored spend.
  #
  # The effective limit of a measure is the task's own value, else the project's default
  # for the same workflow, unless the task has no limit for it. The frontend resolves the
  # same rule for the card (`budgetEntries.ts`); both sides run the cases of
  # `app/frontend/test/taskBudgetCases.json`.
  module Gate
    Stop = Struct.new(:scope_name, :measure, :spent, :limit, :workflow, keyword_init: true) do
      def message
        "Task budget used up: #{scope_name} #{Measure.noun(measure)}, " \
          "#{Measure.format(measure, spent)} of #{Measure.format(measure, limit)}. #{workflow.name} did not start."
      end
    end

    module_function

    # The first used-up limit that covers the run, whole task first, or nil.
    def stop_for(task:, workflow:)
      scope_ids = [ nil, workflow.id ]
      task_rows = TaskBudget.where(board_task_id: task.id, workflow_id: scope_ids).index_by(&:workflow_id)
      default_rows = TaskBudgetDefault.where(project_id: task.board.project_id, workflow_id: scope_ids).index_by(&:workflow_id)
      limits = scope_ids.product(MEASURES).filter_map do |workflow_id, measure|
        limit = effective_limit(task_rows[workflow_id], default_rows[workflow_id], measure)
        [ workflow_id, measure, limit ] if limit
      end
      return if limits.empty?

      spent = live_spend(task)
      workflow_id, measure, limit = limits.find { |id, m, max| spent.dig(id, m).to_i >= max }
      return unless measure

      Stop.new(scope_name: workflow_id ? workflow.name : "Total", measure: measure, spent: spent.dig(workflow_id, measure).to_i,
               limit: limit, workflow: workflow)
    end

    def effective_limit(task_row, default_row, measure)
      return if task_row&.unlimited?(measure)

      task_row&.limit(measure) || default_row&.limit(measure)
    end

    # { workflow_id => { measure => amount }, nil => the whole task }.
    def live_spend(task)
      rows = WorkflowRun.budget_spend_by_workflow_live(task).map { |row| [ row.workflow_id, SpendRecorder.amounts(row) ] }
      per_workflow = rows.to_h
      per_workflow.merge(nil => SpendRecorder.sum(per_workflow.values))
    end
  end
end
