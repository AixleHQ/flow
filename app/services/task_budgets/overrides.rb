# frozen_string_literal: true

module TaskBudgets
  # A person's change to one entry of a task: set its own value, switch it off for
  # this task, or go back to the project's default.
  module Overrides
    MODES = %w[limit unlimited inherit].freeze

    module_function

    def apply!(task:, workflow_id:, measure:, mode:, limit_value: nil)
      measure = measure.to_s.to_sym
      raise Invalid, "Unknown measure: #{measure}" unless MEASURES.include?(measure)
      raise Invalid, "Unknown mode: #{mode}" unless MODES.include?(mode.to_s)

      row = TaskLock.synchronize(task) do
        found = task.task_budgets.find_or_initialize_by(workflow_id: workflow_id)
        case mode.to_s
        when "limit" then set_limit(found, measure, limit_value)
        when "unlimited" then set_unlimited(task, found, measure)
        else clear(found, measure)
        end
        found.save! if found.persisted? || found.any_limit? || MEASURES.any? { |m| found.unlimited?(m) }
        found
      end
      task.touch
      row
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, e.record.errors.full_messages.to_sentence
    end

    def set_limit(row, measure, value)
      raise Invalid, "The limit must be a whole number" unless value.is_a?(Integer)

      row[:"#{measure}_unlimited"] = false
      row[:"#{measure}_budget"] = value
    end
    private_class_method :set_limit

    def set_unlimited(task, row, measure)
      default = task.board.project.task_budget_defaults.find_by(workflow_id: row.workflow_id)
      raise Invalid, "There is no default limit to switch off" unless default&.limit(measure)

      row[:"#{measure}_budget"] = nil
      row[:"#{measure}_unlimited"] = true
    end
    private_class_method :set_unlimited

    def clear(row, measure)
      row[:"#{measure}_budget"] = nil
      row[:"#{measure}_unlimited"] = false
    end
    private_class_method :clear
  end
end
