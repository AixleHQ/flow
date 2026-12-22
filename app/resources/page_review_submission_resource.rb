# frozen_string_literal: true

class PageReviewSubmissionResource < ApplicationResource
  NOTES_TYPE = "Array<{ label: 'change' | 'remove' | 'question' | 'like'; text?: string; anchor?: { selector?: string; flowId?: string; quote?: string; prefix?: string; suffix?: string; node?: string; file?: string } | null }>"

  attributes :id, :reviewer_name, :verified, :verdict, :note, :via, :page_version

  typelize NOTES_TYPE
  attribute :notes do |submission|
    Array(submission.notes)
  end

  typelize :string
  attribute :created_at do |submission|
    submission.created_at.iso8601
  end

  typelize "'delivered' | 'waiting' | 'undeliverable' | null"
  attribute :delivery, &:delivery_state

  typelize "string | null"
  attribute :delivered_at do |submission|
    submission.delivered_at&.iso8601
  end
end
