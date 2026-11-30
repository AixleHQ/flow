# frozen_string_literal: true

# A pull_request link of a board task, as the task page lists it.
class ExternalResourceResource < ApplicationResource
  typelize "number"
  attribute :id

  typelize "string | null"
  attribute :repository do |link|
    link.data["repository"]
  end

  typelize "string | null"
  attribute :number do |link|
    link.data["number"]
  end

  typelize "string | null"
  attribute :title do |link|
    link.data["title"]
  end

  typelize "string | null"
  attribute :url

  typelize "string | null"
  attribute :key

  typelize "string"
  attribute :opened_by do |link|
    link.data["opened_by"].presence || PullRequests::TaskLink::TRIGGER
  end

  typelize "string | null"
  attribute :workflow_name do |link|
    link.data["workflow_name"]
  end
end
