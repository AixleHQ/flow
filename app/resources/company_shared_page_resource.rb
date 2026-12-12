# frozen_string_literal: true

# A page as the company's Pages list shows it to any of the company's own members.
class CompanySharedPageResource < ApplicationResource
  typelize_from Page

  attributes :id, :title, :brief, :latest_version

  typelize :string
  attribute :project_name do |page|
    page.project.name
  end

  typelize :string
  attribute :updated_at do |page|
    page.updated_at.iso8601
  end

  typelize "string | null"
  attribute :unavailable_reason do |page|
    Pages::CompanySharing.unavailable_reason(page)
  end
end
