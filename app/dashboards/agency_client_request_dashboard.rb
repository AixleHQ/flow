# frozen_string_literal: true

require "administrate/base_dashboard"

# Agency proposals and requests; `awaiting_approval:` is the queue of accepted
# requests for workspaces already paying us (docs/design/agency-partners.md §5.3).
class AgencyClientRequestDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number.with_options(searchable: true),
    agency: Field::BelongsTo,
    kind: Field::String.with_options(searchable: false),
    state: Field::String.with_options(searchable: false),
    email: Field::Email.with_options(searchable: true),
    workspace_name: Field::String,
    company: Field::BelongsTo,
    requested_by: Field::BelongsTo.with_options(class_name: "User"),
    answered_by: Field::BelongsTo.with_options(class_name: "User"),
    answered_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p"),
    approved_by: Field::BelongsTo.with_options(class_name: "User"),
    approved_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p"),
    expires_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p"),
    created_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p")
  }.freeze

  COLLECTION_ATTRIBUTES = %i[id agency kind state email company created_at].freeze
  SHOW_PAGE_ATTRIBUTES = %i[id agency kind state email workspace_name company requested_by answered_by answered_at
                            approved_by approved_at expires_at created_at].freeze
  FORM_ATTRIBUTES = [].freeze

  COLLECTION_FILTERS = {
    awaiting_approval: ->(resources) { resources.with_state(:awaiting_approval) },
    open: ->(resources) { resources.open }
  }.freeze

  def display_resource(request) = "#{request.kind.to_s.humanize} ##{request.id}"
end
