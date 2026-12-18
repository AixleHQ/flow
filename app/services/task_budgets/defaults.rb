# frozen_string_literal: true

module TaskBudgets
  # Writes a project's default budget for the whole task or for one workflow.
  module Defaults
    module_function

    MAX_ATTEMPTS = 3

    # `limits` are the row's `<measure>_budget` values, as the controller permitted them: a
    # positive whole number, or nil for no default. A field left out stays as it is. A row left
    # with no limit is deleted. Raises Invalid for a value the model refuses.
    def replace!(project:, workflow:, limits:)
      row = write!(project: project, workflow_id: workflow&.id, limits: limits)
      BoardRefresh.request_project(project)
      row
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, e.record.errors.full_messages.to_sentence
    end

    # Finds the row and applies the fields. Two first writes of the same row both find none; the
    # unique index lets one insert, and the other looks the row up again (the uniqueness validation can refuse it first) and applies its fields
    # to the winner's.
    def write!(project:, workflow_id:, limits:)
      attempts = 0
      begin
        # A savepoint: a failed insert aborts the caller's open transaction in PostgreSQL, so the
        # retry needs the attempt rolled back to its own savepoint first.
        project.task_budget_defaults.transaction(requires_new: true) do
          row = project.task_budget_defaults.find_or_initialize_by(workflow_id: workflow_id)
          row.assign_attributes(limits)
          if row.any_limit?
            row.save!
          elsif row.persisted?
            row.destroy!
          end
          row
        end
      rescue ActiveRecord::RecordNotUnique
        attempts += 1
        retry if attempts < MAX_ATTEMPTS
        raise
      rescue ActiveRecord::RecordInvalid => e
        # The uniqueness validation sees the winner's row before the index does.
        attempts += 1
        retry if attempts < MAX_ATTEMPTS && e.record.errors.of_kind?(:workflow_id, :taken)
        raise
      end
    end

    # A column's budget edits the default row of the workflow bound to the column. A column
    # without a workflow has no budget to hold.
    def replace_for_column!(project:, column:, limits:)
      workflow = column.column_workflow_binding&.workflow
      return replace!(project: project, workflow: workflow, limits: limits) if workflow

      raise Invalid, "A budget needs a workflow bound to the column" if limits.values.any?
    end
  end
end
