# frozen_string_literal: true

class TaskBudgetEntryResource < ApplicationResource
  typelize "number | null"
  attribute :workflow_id

  typelize "string | null"
  attribute :workflow_name

  typelize "\"time\" | \"cost\" | \"tokens\" | \"runs\""
  attribute :measure do |entry|
    entry.measure.to_s
  end

  typelize "number | null"
  attribute :limit

  typelize :number
  attribute :spent

  typelize "\"inherited\" | \"overridden\" | \"own\" | \"unlimited\""
  attribute :source do |entry|
    entry.source.to_s
  end

  typelize :boolean
  attribute :used_up do |entry|
    entry.used_up?
  end

  typelize :string
  attribute :label

  typelize "string | null"
  attribute :amounts do |entry|
    entry.limited? ? entry.amounts : nil
  end
end
