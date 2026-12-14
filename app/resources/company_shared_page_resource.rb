# frozen_string_literal: true

# A page as the company's Pages list shows it to any of the company's own members.
class CompanySharedPageResource < ApplicationResource
  typelize_from Page

  attributes :id, :title, :brief, :latest_version

  # Sharing a page shows the page, not its project: one hidden from the viewer is
  # named for its owner (Project.names_for, docs/design/project-visibility.md).
  typelize :string
  attribute :project_name do |page|
    params.fetch(:project_names).fetch(page.project_id)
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
