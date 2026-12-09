# frozen_string_literal: true

class PageVersionResource < ApplicationResource
  attributes :number, :source, :byte_size, :file_count

  typelize :string
  attribute :created_at do |version|
    version.created_at.iso8601
  end
end
