# frozen_string_literal: true

module TaskBudgets
  # One effective limit of a task: a measure over the whole task or over one
  # workflow's runs, with what has been spent against it. `limit` is nil for "no
  # limit for this task". `source` is :inherited, :overridden, :own or :unlimited.
  Entry = Struct.new(:workflow_id, :workflow_name, :measure, :limit, :spent, :source, keyword_init: true) do
    def limited? = !limit.nil?

    def used_up? = limited? && spent >= limit

    def ratio = limited? ? [ spent.to_f / limit, 1.0 ].min : 0.0

    def scope_name = workflow_id ? workflow_name : "Total"

    def label = "#{scope_name} #{Measure.noun(measure)}"

    def amounts = "#{Measure.format(measure, spent)} of #{Measure.format(measure, limit)}"
  end
end
