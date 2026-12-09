# frozen_string_literal: true

require "administrate/base_dashboard"

class PageDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number.with_options(searchable: true),
    public_id: Field::String.with_options(searchable: true),
    title: Field::String.with_options(searchable: true),
    project: Field::BelongsTo,
    owner: Field::BelongsTo.with_options(class_name: "User"),
    state: Field::String,
    chat_enabled: Field::Boolean,
    latest_version: Field::Number,
    expires_at: Field::DateTime.with_options(format: "%b %-d, %Y %H:%M"),
    taken_down_at: Field::DateTime.with_options(format: "%b %-d, %Y %H:%M"),
    taken_down_reason: Field::String,
    created_at: Field::DateTime.with_options(format: "%b %-d, %Y %H:%M")
  }.freeze

  COLLECTION_ATTRIBUTES = %i[id public_id title project state chat_enabled taken_down_at created_at].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id public_id title project owner state chat_enabled latest_version expires_at taken_down_at taken_down_reason created_at
  ].freeze

  FORM_ATTRIBUTES = %i[].freeze

  COLLECTION_FILTERS = {}.freeze

  def display_resource(page)
    "#{page.title} (#{page.public_id})"
  end
end
