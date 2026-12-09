# frozen_string_literal: true

FactoryBot.define do
  factory :page do
    project factory: %i[project standalone]
    sequence(:title) { |n| "Page #{n}" }

    trait :paused do
      state { "paused" }
    end

    trait :off do
      state { "off" }
    end

    trait :expired do
      expires_at { 1.day.ago }
    end

    trait :taken_down do
      taken_down_at { Time.current }
      taken_down_reason { "Taken down by an operator" }
    end

    # Version 1 stored, as Pages::Bundle leaves a page after its first publish.
    trait :published do
      latest_version { 1 }
      after(:create) { |page| create(:page_version, page: page, number: 1) }
    end
  end
end
