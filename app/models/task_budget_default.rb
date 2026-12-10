# frozen_string_literal: true

# A project's default budget of a task, for the whole task (workflow_id nil) or for
# the runs of one workflow. Inherited by every task that does not override it.
class TaskBudgetDefault < ApplicationRecord
  belongs_to :project
  belongs_to :workflow, optional: true

  include BudgetLimits

  validates :workflow_id, uniqueness: { scope: :project_id }
end
