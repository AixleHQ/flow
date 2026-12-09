# frozen_string_literal: true

FactoryBot.define do
  factory :page_review_submission do
    page_review
    reviewer_name { "Sam Reviewer" }
    via { "page" }
  end
end
