# frozen_string_literal: true

module TaskBudgets
  # Writes a project's default budget for the whole task or for one workflow.
  module Defaults
    module_function

    # `limits` maps measures to a positive Integer or nil (no default). A row whose four
    # limits are all nil is deleted. Raises Invalid for anything else.
    def replace!(project:, workflow:, limits:)
      limits = Limits.strict!(limits)
      row = project.task_budget_defaults.find_or_initialize_by(workflow_id: workflow&.id)
      row.assign_attributes(limits.transform_keys { |measure| :"#{measure}_budget" })
      if row.any_limit?
        row.save!
      else
        row.destroy! if row.persisted?
      end
      row
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, e.record.errors.full_messages.to_sentence
    end

    # The default row of `workflow` (nil = whole task), or nil.
    def for_workflow(project:, workflow:)
      project.task_budget_defaults.find_by(workflow_id: workflow&.id)
    end
  end
end
