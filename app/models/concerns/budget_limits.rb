# frozen_string_literal: true

# The four limit columns shared by TaskBudgetDefault and TaskBudget: null, or a
# positive number of seconds, cents, tokens or runs.
module BudgetLimits
  extend ActiveSupport::Concern

  # What a task spends and a budget caps: time in seconds, cost in cents, tokens, runs.
  MEASURES = %i[time cost tokens runs].freeze

  included do
    MEASURES.each do |measure|
      validates :"#{measure}_budget", numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
    end

    validates :workflow_id, tenant_ids: { model: Workflow }, allow_nil: true,
                            if: -> { new_record? || will_save_change_to_workflow_id? }
  end

  def limit(measure) = self[:"#{measure}_budget"]

  def any_limit?
    MEASURES.any? { |measure| limit(measure) }
  end
end
