# frozen_string_literal: true

require "administrate/base_dashboard"

# Partner agencies (docs/design/agency-partners.md §8.3). Staff, clients, own
# workspaces and delegated rows are managed on the agency's page.
class AgencyDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number.with_options(searchable: true),
    name: Field::String.with_options(searchable: true),
    slug: Field::String.with_options(searchable: true),
    state: Field::String.with_options(searchable: false),
    contact_email: Field::Email,
    notes: Field::Text,
    created_by: Field::BelongsTo.with_options(class_name: "User"),
    created_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p"),
    updated_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p")
  }.freeze

  COLLECTION_ATTRIBUTES = %i[id name slug state contact_email created_at].freeze
  SHOW_PAGE_ATTRIBUTES = %i[id name slug state contact_email notes created_by created_at updated_at].freeze
  FORM_ATTRIBUTES = %i[name slug contact_email notes].freeze

  COLLECTION_FILTERS = {
    active: ->(resources) { resources.with_state(:active) },
    suspended: ->(resources) { resources.with_state(:suspended) },
    terminated: ->(resources) { resources.with_state(:terminated) }
  }.freeze

  def display_resource(agency) = agency.name
end
