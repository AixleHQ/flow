# frozen_string_literal: true

FactoryBot.define do
  # The task takes its column's project; `board:` is accepted for tests that
  # name the board the column sits on.
  factory :board_task do
    transient do
      board { nil }
    end

    sequence(:title) { |n| "Task #{n}" }
    board_column { nil }
    project { board_column&.project || board&.project }
    task_type { :not_specified }
  end
end
