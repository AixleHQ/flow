# frozen_string_literal: true

FactoryBot.define do
  # `board:` places the column on that board (at `position:`, else at its end)
  # and takes the board's project.
  factory :board_column do
    transient do
      board { nil }
      position { nil }
    end

    sequence(:name) { |n| "Column #{n}" }
    project { board&.project }

    after(:create) do |column, evaluator|
      evaluator.board&.place!(column, position: evaluator.position)
    end
  end
end
