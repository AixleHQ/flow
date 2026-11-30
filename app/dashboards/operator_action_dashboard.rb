# frozen_string_literal: true

require "administrate/base_dashboard"

# The list is always newest first and its columns do not sort: Administrate's
# sort links keep only its own parameters, and would drop the page's filters
# (Admin::OperatorActionsController).
class OperatorActionDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number,
    created_at: Field::DateTime.with_options(format: "%b %-d, %Y %H:%M:%S", sortable: false),
    operator: Field::BelongsTo.with_options(searchable: false),
    operator_email: Field::String.with_options(sortable: false),
    company: Field::BelongsTo.with_options(searchable: false, sortable: false),
    summary: Field::String.with_options(searchable: false, sortable: false, truncate: 160),
    endpoint: Field::String,
    http_method: Field::String.with_options(searchable: false),
    path: Field::Text.with_options(searchable: true),
    status: Field::Number.with_options(searchable: false, sortable: false),
    subject_type: Field::String,
    subject_id: Field::String,
    subject_label: Field::String,
    request_params: PrettyJsonField,
    record_changes: ChangedFieldsField,
    remote_address: Field::String.with_options(sortable: false),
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

  COLLECTION_FILTERS = {}.freeze

  def display_resource(action)
    "##{action.id} #{action.summary}"
  end
end
