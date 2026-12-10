# frozen_string_literal: true

module TaskBudgets
  # A person's change to a task's own budget row, for the whole task (workflow_id nil) or for
  # one workflow: another limit, "no limit for this task", or a nil limit to take the default.
  module Overrides
    module_function

    # `limits` are the row's `<measure>_budget` and `<measure>_unlimited` values, as the
    # controller permitted them; a field left out stays as it is, and the model refuses a
    # value of the wrong type. `workflow_id` is nil (the whole task) or an Integer: it picks
    # the row before the model sees it, so a value of another type is refused here.
    def apply!(task:, workflow_id:, limits:)
      raise Invalid, "workflow_id must be a whole number or empty" unless workflow_id.nil? || workflow_id.is_a?(Integer)

      row = TaskLock.synchronize(task) do
        found = task.task_budgets.find_or_initialize_by(workflow_id: workflow_id)
        found.assign_attributes(limits)
        # A new row that overrides nothing is not stored, but its values are still checked.
        found.persisted? || found.overriding? ? found.save! : found.validate!
        found
      end
      task.touch
      row
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, e.record.errors.full_messages.to_sentence
    end
  end
end
