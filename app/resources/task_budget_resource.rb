# frozen_string_literal: true

# A task's budget row as stored: its own limits, the "no limit for this task" flags and
# the spend. The frontend works with the row, not with a reshaped copy.
class TaskBudgetResource < ApplicationResource
  attributes :id, :board_task_id, :workflow_id,
             :time_budget, :cost_budget, :tokens_budget, :runs_budget,
             :time_unlimited, :cost_unlimited, :tokens_unlimited, :runs_unlimited,
             :time_spend, :cost_spend, :tokens_spend, :runs_spend
end
