# frozen_string_literal: true

FactoryBot.define do
  factory :page_review do
    page
    project { page.project }
    mode { "interactive" }
    page_version { [ page.latest_version, 1 ].max }

    trait :gated do
      mode { "gated" }
    end
  end
end
