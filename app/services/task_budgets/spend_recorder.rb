# frozen_string_literal: true

module TaskBudgets
  # Stores the spend of a task's ended runs for the card (docs/design/task-budgets.md
  # §3.6). It recomputes from the runs and never adds, so a repeated or reordered
  # call gives the same rows. Called in the transaction that ends a session
  # (`Sessions::Lifecycle`) or a run (`WorkflowRunStateMachine`), with no job.
  module SpendRecorder
    ZERO = MEASURES.index_with { 0 }.freeze

    module_function

    # The recompute a run's end asks for; a run with no task has no budget.
    def record_run!(run)
      task = run&.board_task
      record!(task, workflow_id: run.workflow_id) if task
    end

    # Writes the whole-task row and the row of `workflow_id`; their limits stay as they are.
    def record!(task, workflow_id:)
      TaskLock.synchronize(task) do
        per_workflow = WorkflowRun.budget_spend_by_workflow(task).to_h { |row| [ row.workflow_id, amounts(row) ] }
        upsert(task, nil, sum(per_workflow.values), :index_task_budgets_whole_task)
        upsert(task, workflow_id, per_workflow.fetch(workflow_id, ZERO), :index_task_budgets_per_workflow) if workflow_id
      end
      # `upsert_all` skips callbacks: ask for the refresh the card needs once the spend is committed.
      task.touch
    end

    def amounts(row)
      { time: row[:seconds].to_i, cost: row[:cost_cents].to_i, tokens: row[:tokens].to_i, runs: row[:runs].to_i }
    end

    def sum(rows)
      rows.each_with_object(ZERO.dup) { |amount, total| MEASURES.each { |measure| total[measure] += amount[measure] } }
    end

    def upsert(task, workflow_id, amount, index)
      attributes = { board_task_id: task.id, workflow_id: workflow_id }
                   .merge(MEASURES.to_h { |measure| [ :"#{measure}_spend", amount.fetch(measure) ] })
      TaskBudget.upsert_all([ attributes ], unique_by: index, update_only: MEASURES.map { |measure| :"#{measure}_spend" })
    end
    private_class_method :upsert
  end
end
