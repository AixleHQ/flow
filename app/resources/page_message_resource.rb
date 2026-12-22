# frozen_string_literal: true

class PageMessageResource < ApplicationResource
  attributes :id, :n, :role, :author_name, :body, :via, :state, :canvas_version, :conversation, :reply_to_n

  typelize :string
  attribute :text do |message|
    message.text
  end

  typelize PageReviewSubmissionResource::NOTES_TYPE
  attribute :notes do |message|
    Array(message.notes)
  end

  typelize :boolean
  attribute :verified do |message|
    !message.visitor?
  end

  typelize :string
  attribute :created_at do |message|
    message.created_at.iso8601
  end
end
