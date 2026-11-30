# frozen_string_literal: true

require "administrate/base_dashboard"

class OperatorActionDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number,
    created_at: Field::DateTime.with_options(format: "%b %-d, %Y %H:%M:%S"),
    operator: Field::BelongsTo.with_options(searchable: false),
    operator_email: Field::String,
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
    status
    remote_address
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    created_at
    operator_email
    operator
    summary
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

  # `operator:<user id>` in the search box: what one operator did.
  COLLECTION_FILTERS = {
    operator: ->(resources, id) { resources.where(operator_id: id) }
  }.freeze

  def display_resource(action)
    "##{action.id} #{action.summary}"
  end
end
