# frozen_string_literal: true

module TaskBudgets
  # Writes a project's default budget for the whole task or for one workflow.
  module Defaults
    module_function

    # `fields` are the row's `<measure>_budget` values: a positive Integer, or nil for no
    # default. A field left out stays as it is. A row left with no limit is deleted. Raises
    # Invalid for anything else.
    def replace!(project:, workflow:, fields:)
      fields = Limits.strict!(fields, allowed: Limits::BUDGET_FIELDS)
      row = project.task_budget_defaults.find_or_initialize_by(workflow_id: workflow&.id)
      row.assign_attributes(fields)
      if row.any_limit?
        row.save!
      else
        row.destroy! if row.persisted?
      end
      BoardRefresh.request(project.board)
      row
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, e.record.errors.full_messages.to_sentence
    end

    # A column's budget edits the default row of the workflow bound to the column. `fields` is
    # the raw request value, so a nested or array value is refused, not dropped. A column
    # without a workflow has no budget to hold.
    def replace_for_column!(project:, column:, fields:)
      workflow = column.column_workflow_binding&.workflow
      strict = Limits.strict!(fields, allowed: Limits::BUDGET_FIELDS)
      return replace!(project: project, workflow: workflow, fields: strict) if workflow

      raise Invalid, "A budget needs a workflow bound to the column" if strict.values.any?
    end
  end
end
