# frozen_string_literal: true

# A pull_request link of a board task, as the task page lists it.
class ExternalResourceResource < ApplicationResource
  typelize id: "number", url: "string | null", key: "string | null"
  attributes :id, :url, :key

  # Stored as the repository's `full_name` when the link was made; shown as its display name.
  typelize "string | null"
  attribute :repository do |link|
    Repository.display_name(link.data["repository"])
  end

  typelize "string | null"
  attribute :number do |link|
    link.data["number"]
  end

  typelize "string | null"
  attribute :title do |link|
    link.data["title"]
  end

  typelize "string"
  attribute :opened_by do |link|
    link.data["opened_by"].presence || PullRequests::TaskLink::TRIGGER
  end

  typelize "string | null"
  attribute :workflow_name do |link|
    link.data["workflow_name"]
  end
end
