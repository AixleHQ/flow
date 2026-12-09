# frozen_string_literal: true

# A project's default budget row as stored: the whole task (workflow_id null) or one workflow.
class TaskBudgetDefaultResource < ApplicationResource
  attributes :id, :project_id, :workflow_id,
             :time_budget, :cost_budget, :tokens_budget, :runs_budget
end
