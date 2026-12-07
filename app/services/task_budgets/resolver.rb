# frozen_string_literal: true

module TaskBudgets
  # The effective entries of one task (docs/design/task-budgets.md §3.2): the task's
  # own value, else the project's default for the same workflow, unless the task has
  # no limit for that measure.
  module Resolver
    module_function

    # `spend` answers `(workflow_id, measure)` with the amount spent. Entries come
    # back whole task first, then by workflow, in measure order.
    def entries(task_rows:, default_rows:, workflow_names:, spend:)
      own = task_rows.index_by(&:workflow_id)
      defaults = default_rows.index_by(&:workflow_id)
      keys = ([ nil ] + task_rows.map(&:workflow_id) + default_rows.map(&:workflow_id)).uniq
      keys.flat_map do |workflow_id|
        MEASURES.filter_map do |measure|
          entry(workflow_id, measure, own[workflow_id], defaults[workflow_id], workflow_names, spend)
        end
      end
    end

    def entry(workflow_id, measure, task_row, default_row, workflow_names, spend)
      own_limit = task_row&.limit(measure)
      default_limit = default_row&.limit(measure)
      unlimited = task_row&.unlimited?(measure)
      return if !unlimited && !own_limit && !default_limit

      source = if unlimited then :unlimited
      elsif own_limit && default_limit then :overridden
      elsif own_limit then :own
      else :inherited
      end
      Entry.new(workflow_id: workflow_id, workflow_name: workflow_names[workflow_id], measure: measure,
                limit: unlimited ? nil : (own_limit || default_limit), spent: spend.call(workflow_id, measure),
                source: source)
    end
    private_class_method :entry
  end
end
