# frozen_string_literal: true

module ToolOutputs
  # A page review with its feedback as Markdown (Pages::Feedback), for list_project_reviews.
  class PageReviewWithFeedbackResource < PageReviewResource
    typelize :string
    attribute(:feedback) { |review| Pages::Feedback.review(review) }
  end
end
