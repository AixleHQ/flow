# frozen_string_literal: true

require "administrate/base_dashboard"

class OperatorActionDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number,
    created_at: Field::DateTime.with_options(format: "%b %-d, %Y %H:%M:%S"),
    operator: Field::BelongsTo.with_options(searchable: false),
    operator_email: Field::String,
    company: Field::BelongsTo.with_options(searchable: false),
    summary: Field::String.with_options(searchable: false, truncate: 160),
    endpoint: Field::String,
    http_method: Field::String.with_options(searchable: false),
    path: Field::Text.with_options(searchable: true),
    status: Field::Number.with_options(searchable: false),
    subject_type: Field::String,
    subject_id: Field::String,
    subject_label: Field::String,
    request_params: PrettyJsonField,
    record_changes: ChangedFieldsField,
    remote_address: Field::String,
    request_uuid: Field::String.with_options(searchable: false),
    user_agent: Field::String.with_options(searchable: false)
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    created_at
    operator_email
    summary
    company
    status
    remote_address
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    created_at
    operator_email
    operator
    summary
    company
    http_method
    path
    status
    endpoint
    subject_type
    subject_id
    subject_label
    request_params
    record_changes
    remote_address
    user_agent
    request_uuid
  ].freeze

  FORM_ATTRIBUTES = %i[].freeze

  # In the search box: `operator:<user id>`, `company:<company id>`, and
  # `since:<YYYY-MM-DD>` / `until:<YYYY-MM-DD>` (whole days, UTC). An unreadable
  # date matches nothing rather than everything.
  COLLECTION_FILTERS = {
    operator: ->(resources, id) { resources.where(operator_id: id) },
    company: ->(resources, id) { resources.where(company_id: id) },
    since: ->(resources, day) { (date = parse_day(day)) ? resources.where(created_at: date.beginning_of_day..) : resources.none },
    until: ->(resources, day) { (date = parse_day(day)) ? resources.where(created_at: ..date.end_of_day) : resources.none }
  }.freeze

  def self.parse_day(text)
    Date.iso8601(text.to_s).in_time_zone("UTC")
  rescue Date::Error
    nil
  end

  def display_resource(action)
    "##{action.id} #{action.summary}"
  end
end
