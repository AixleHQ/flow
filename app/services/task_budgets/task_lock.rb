# frozen_string_literal: true

module TaskBudgets
  # One transaction-scoped advisory lock per task. Whoever writes the task's budget
  # rows (the spend recorder and a person's override) takes it, so a first-row insert
  # by one cannot collide with the other's upsert (docs/design/task-budgets.md §3.6).
  module TaskLock
    module_function

    def synchronize(task, &)
      TaskBudget.transaction do
        TaskBudget.connection.execute(
          TaskBudget.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", "task_budget_spend:#{task.id}" ])
        )
        yield
      end
    end
  end
end
