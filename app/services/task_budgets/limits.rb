# frozen_string_literal: true

module TaskBudgets
  # The fields of a budget row a person may write: `<measure>_budget` on a default row, and
  # with `<measure>_unlimited` on a task's own row. A controller permits them with Strong
  # Parameters and passes the values on as named arguments; the models check the types.
  module Limits
    BUDGET_FIELDS = MEASURES.map { |measure| :"#{measure}_budget" }.freeze
    UNLIMITED_FIELDS = MEASURES.map { |measure| :"#{measure}_unlimited" }.freeze
    TASK_FIELDS = (BUDGET_FIELDS + UNLIMITED_FIELDS).freeze
  end
end
