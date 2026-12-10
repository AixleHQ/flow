# frozen_string_literal: true

# Task budgets: caps on the time, cost, tokens and runs a task may spend
# (docs/design/task-budgets.md).
module TaskBudgets
  MEASURES = BudgetLimits::MEASURES

  # A limit was refused: the message says why.
  Invalid = Class.new(StandardError)
end
