# frozen_string_literal: true

module ToolOutputs
  # One page review as the review tools return it. A field with no value is left out, not null.
  class PageReviewResource < BaseResource
    PRESENT = proc { |_review, value| !value.nil? }

    typelize_from PageReview

    typelize :number
    attribute(:review_id, &:id)

    attributes :project_id

    typelize :string
    attribute(:page_id) { |review| review.page.public_id }

    typelize :string
    attribute(:page_title) { |review| review.page.title }

    typelize :string
    attribute(:url) { |review| review.page.url }

    attribute(:state) { |review| review.state.to_s }

    attribute(:mode) { |review| review.mode.to_s }

    typelize :string
    attribute(:verdict, if: PRESENT) { |review| review.verdict&.to_s }

    typelize :string
    attribute(:note, if: PRESENT, &:note)

    typelize :number
    attribute(:version, &:page_version)

    typelize :string
    attribute(:step, if: PRESENT) { |review| review.step_run&.step&.name }

    typelize :number
    attribute(:run_id, if: PRESENT, &:workflow_run_id)

    typelize :number
    attribute(:task_number, if: PRESENT) { |review| review.board_task&.number }

    typelize :string
    attribute(:opened_at) { |review| review.created_at.iso8601 }
  end
end
