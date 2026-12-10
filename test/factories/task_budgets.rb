# frozen_string_literal: true

FactoryBot.define do
  factory :task_budget_default do
    project
    workflow { nil }
  end

  factory :task_budget do
    board_task
    workflow { nil }
  end
end
