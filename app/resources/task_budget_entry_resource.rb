# frozen_string_literal: true

class TaskBudgetEntryResource < ApplicationResource
  typelize "number | null"
  attribute :workflow_id do |entry|
    entry.workflow_id
  end

  typelize "string | null"
  attribute :workflow_name do |entry|
    entry.workflow_name
  end

  typelize "\"time\" | \"cost\" | \"tokens\" | \"runs\""
  attribute :measure do |entry|
    entry.measure.to_s
  end

  typelize "number | null"
  attribute :limit do |entry|
    entry.limit
  end

  typelize :number
  attribute :spent do |entry|
    entry.spent
  end

  typelize "\"inherited\" | \"overridden\" | \"own\" | \"unlimited\""
  attribute :source do |entry|
    entry.source.to_s
  end

  typelize :boolean
  attribute :used_up do |entry|
    entry.used_up?
  end

  typelize :string
  attribute :label do |entry|
    entry.label
  end

  typelize "string | null"
  attribute :amounts do |entry|
    entry.limited? ? entry.amounts : nil
  end
end
