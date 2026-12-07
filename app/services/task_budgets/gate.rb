# frozen_string_literal: true

module TaskBudgets
  # The launch check (docs/design/task-budgets.md §3.3): is a limit that covers a run
  # of `workflow` used up? It counts every run of the task, unfinished ones too, and
  # never reads the stored spend.
  module Gate
    Stop = Struct.new(:entry, :workflow, keyword_init: true) do
      def message
        "Task budget used up: #{entry.label}, #{entry.amounts}. #{workflow.name} did not start."
      end
    end

    module_function

    # The first used-up entry that covers the run, whole task first, or nil.
    def stop_for(task:, workflow:)
      scope_ids = [ nil, workflow.id ]
      project_id = task.board.project_id
      task_rows = TaskBudget.where(board_task_id: task.id, workflow_id: scope_ids).to_a
      default_rows = TaskBudgetDefault.where(project_id: project_id, workflow_id: scope_ids).to_a
      names = { workflow.id => workflow.name }

      return unless Resolver.entries(task_rows: task_rows, default_rows: default_rows, workflow_names: names,
                                     spend: ->(*) { 0 }).any?(&:limited?)

      spent = live_spend(task)
      entries = Resolver.entries(task_rows: task_rows, default_rows: default_rows, workflow_names: names,
                                 spend: ->(workflow_id, measure) { spent.dig(workflow_id, measure) || 0 })
      entry = entries.find(&:used_up?)
      Stop.new(entry: entry, workflow: workflow) if entry
    end

    # { workflow_id => { measure => amount }, nil => the whole task }.
    def live_spend(task)
      rows = WorkflowRun.budget_spend_by_workflow_live(task).map { |row| [ row.workflow_id, SpendRecorder.amounts(row) ] }
      per_workflow = rows.to_h
      per_workflow.merge(nil => SpendRecorder.sum(per_workflow.values))
    end
  end
end
