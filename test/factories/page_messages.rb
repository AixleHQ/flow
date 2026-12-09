# frozen_string_literal: true

FactoryBot.define do
  factory :page_message do
    page
    sequence(:n) { |n| n }
    role { "visitor" }
    body { "Could the chart show last quarter too?" }
    via { "page" }
    state { "queued" }

    trait :agent do
      role { "agent" }
      author_name { "Agent" }
      state { "answered" }
    end

    trait :delivered do
      state { "delivered" }
      delivered_at { Time.current }
    end
  end
end
