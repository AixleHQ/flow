# frozen_string_literal: true

# A task's limits that differ from the project's defaults, and its stored spend, for
# the whole task (workflow_id nil) or for the runs of one workflow. The spend is
# written by TaskBudgets::SpendRecorder; no row means zero.
class TaskBudget < ApplicationRecord
  belongs_to :board_task
  belongs_to :workflow, optional: true

  include BudgetLimits

  validates :workflow_id, uniqueness: { scope: :board_task_id }
  validate :unlimited_flags_are_boolean
  validate :unlimited_excludes_limit

  def project = board_task&.board&.project

  def unlimited?(measure) = self[:"#{measure}_unlimited"]

  def spend(measure) = self[:"#{measure}_spend"]

  # The row changes what the project's defaults would give the task.
  def overriding? = any_limit? || BudgetLimits::MEASURES.any? { |measure| unlimited?(measure) }

  private

  def unlimited_excludes_limit
    BudgetLimits::MEASURES.each do |measure|
      errors.add(:"#{measure}_budget", "can't be set when there is no limit for this task") if unlimited?(measure) && limit(measure)
    end
  end

  # Active Record casts "yes" to true: the value as sent must be true or false.
  def unlimited_flags_are_boolean
    BudgetLimits::MEASURES.each do |measure|
      field = :"#{measure}_unlimited"
      next unless attribute_came_from_user?(field.to_s)

      errors.add(field, "must be true or false") unless [ true, false ].include?(read_attribute_before_type_cast(field.to_s))
    end
  end
end
