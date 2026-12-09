# frozen_string_literal: true

module TaskBudgets
  # A person's change to a task's own budget row, for the whole task (workflow_id nil) or for
  # one workflow: another limit, "no limit for this task", or a nil limit to take the default.
  module Overrides
    module_function

    # `fields` are the row's `<measure>_budget` and `<measure>_unlimited` values; a field left
    # out stays as it is.
    def apply!(task:, workflow_id:, fields:)
      fields = Limits.strict!(fields, allowed: Limits::TASK_FIELDS)
      row = TaskLock.synchronize(task) do
        found = task.task_budgets.find_or_initialize_by(workflow_id: workflow_id)
        found.assign_attributes(fields)
        found.save! if found.persisted? || found.overriding?
        found
      end
      task.touch
      row
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, e.record.errors.full_messages.to_sentence
    end
  end
end
