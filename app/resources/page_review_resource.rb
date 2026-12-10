# frozen_string_literal: true

class PageReviewResource < ApplicationResource
  attributes :id, :mode, :state, :verdict, :note, :page_version, :page_id

  typelize :string
  attribute :page_public_id do |review|
    review.page.public_id
  end

  typelize :string
  attribute :page_title do |review|
    review.page.title
  end

  typelize "number | null"
  attribute :session_id do |review|
    review.session_id
  end

  typelize "string | null"
  attribute :step_name do |review|
    review.step_run&.step&.name
  end

  typelize "number | null"
  attribute :workflow_run_id, &:workflow_run_id

  typelize "number | null"
  attribute :board_task_number do |review|
    review.board_task&.number
  end

  typelize "string | null"
  attribute :board_task_title do |review|
    review.board_task&.title
  end

  typelize "string | null"
  attribute :requested_by_name do |review|
    review.requested_by&.name
  end

  typelize "string | null"
  attribute :closed_by_name, &:closer_name

  typelize "'session_ended' | null"
  attribute :closed_reason do |review|
    review.closed_reason&.to_s
  end

  typelize "string | null"
  attribute :closed_at do |review|
    review.closed_at&.iso8601
  end

  typelize :boolean
  attribute :gated do |review|
    review.gate_id.present?
  end

  # Where the review's gate sends its task on each verdict; null runs the task's column again.
  typelize "string | null"
  attribute :on_pass do |review|
    review.gate&.on_pass_column&.name
  end

  typelize "string | null"
  attribute :on_fail do |review|
    review.gate&.on_fail_column&.name
  end

  # length, not size: size answers from a preloaded association without reading it, and
  # Bullet then reports the preload as unused.
  typelize :number
  attribute :submissions_count do |review|
    review.submissions.length
  end

  typelize :string
  attribute :created_at do |review|
    review.created_at.iso8601
  end
end
