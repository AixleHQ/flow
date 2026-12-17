# frozen_string_literal: true

require "administrate/base_dashboard"

class CompanyDashboard < Administrate::BaseDashboard
  include DashboardConcern

  ATTRIBUTE_TYPES = {
    id: Field::Number.with_options(searchable: true),
    name: Field::String,
    slug: Field::String,
    email_domain: Field::String,
    display_name: Field::String,
    logo_url: Field::String,
    logo: Field::Shrine,
    auto_accept_users: Field::Boolean,
    primary_color: Field::String.with_options(searchable: false),
    secondary_color: Field::String.with_options(searchable: false),
    state: Field::Select.with_options(
      include_blank: false,
      collection: ->(field) { available_states_collection(field, :state) }
    ),
    state_event: Field::Select.with_options(
      # Virtual AASM transition attribute (no DB column) — must not be searchable,
      # or Administrate builds a LIKE against companies.state_event and crashes.
      searchable: false,
      include_blank: true,
      collection: ->(field) { available_events_collection(field, :state) }
    ),
    settings: Field::JSONB,
    # An operator's override. A company that pays moves between these on its
    # own, through the allowance and Stripe's webhooks; setting it running here
    # without a Stripe customer starts a new trial (Admin::CompaniesController).
    billing_state: Field::Select.with_options(
      include_blank: false,
      collection: Company::BILLING_STATES
    ),
    # Read-only, and deliberately absent from the form attributes: the provider
    # follows from a subscription existing, so an operator who could type it
    # here could claim a company is billed by a system that has never heard of
    # it. Shown because once an installation holds more than one, "who is
    # charging this customer" stops being answerable from the fact that they pay.
    billing_provider: Field::String.with_options(searchable: true),
    # Virtual, so never searchable: Administrate would build a LIKE against a
    # column that is not there.
    session_concurrency_limit: CompanyCapacityField.with_options(searchable: false),
    managed_by_aixle: Field::Boolean,
    # Who the account is to us, which the dashboard counts apart. Labels only.
    account_segment: Field::Select.with_options(
      include_blank: false,
      collection: Company::ACCOUNT_SEGMENTS
    ),
    # Set the first time a subscription bills the company; one that ever paid
    # cannot be marked for deletion. Read-only.
    first_paid_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p"),
    # Set when the company is marked for deletion, cleared when it is restored.
    deletion_due_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p"),
    analytics_enabled: Field::Boolean,
    trial_started_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p"),
    trial_last_day: CompanyTrialField.with_options(searchable: false),
    initial_admin_email: Field::Email.with_options(searchable: false),
    invite_emails: Field::Text.with_options(
      searchable: false,
      input_options: { rows: 4, placeholder: "jane@example.com\njohn@example.com" }
    ),
    invite_role: Field::Select.with_options(
      searchable: false,
      include_blank: false,
      collection: -> { CompanyMembership.role.options }
    ),
    users: Field::HasMany,
    projects: Field::HasMany,
    created_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p"),
    updated_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p")
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    id
    name
    email_domain
    state
    account_segment
    billing_state
    billing_provider
    managed_by_aixle
    session_concurrency_limit
    users
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    name
    slug
    email_domain
    display_name
    logo
    logo_url
    auto_accept_users
    primary_color
    secondary_color
    state
    deletion_due_at
    account_segment
    billing_state
    billing_provider
    first_paid_at
    trial_started_at
    trial_last_day
    managed_by_aixle
    analytics_enabled
    settings
    session_concurrency_limit
    users
    projects
    created_at
    updated_at
  ].freeze

  FORM_ATTRIBUTES = %i[
    name
    email_domain
    display_name
    logo
    auto_accept_users
    primary_color
    secondary_color
    state_event
    account_segment
    managed_by_aixle
    billing_state
    trial_last_day
    analytics_enabled
    settings
    session_concurrency_limit
    invite_emails
    invite_role
  ].freeze

  FORM_ATTRIBUTES_NEW = %i[
    name
    email_domain
    display_name
    logo
    auto_accept_users
    primary_color
    secondary_color
    account_segment
    managed_by_aixle
    trial_last_day
    session_concurrency_limit
    initial_admin_email
    invite_emails
    invite_role
  ].freeze

  COLLECTION_FILTERS = {
    active: ->(resources) { resources.active },
    suspended: ->(resources) { resources.suspended },
    archived: ->(resources) { resources.archived },
    pending_deletion: ->(resources) { resources.pending_deletion },
    internal: ->(resources) { resources.where(account_segment: "internal") },
    partner: ->(resources) { resources.where(account_segment: "partner") },
    trialing: ->(resources) { resources.where(billing_state: "trialing") },
    billing_blocked: ->(resources) { resources.where(billing_state: "blocked") },
    managed_by_aixle: ->(resources) { resources.where(managed_by_aixle: true) }
  }.freeze

  # Trials exist only where we host; anywhere else the field could only be refused.
  def form_attributes(action = nil)
    Deployment.saas? ? super : super - [ :trial_last_day ]
  end

  def display_resource(company)
    company.name
  end
end
