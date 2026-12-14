# frozen_string_literal: true

require "administrate/base_dashboard"

class AgentCredentialDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::Number.with_options(searchable: true),
    user: Field::BelongsTo.with_options(searchable: true, searchable_fields: %w[email name]),
    agent_type: Field::Select.with_options(
      include_blank: false,
      collection: CompanyMembership::AVAILABLE_AGENTS
    ),
    status: Field::String,
    metadata: Field::String.with_options(truncate: 100, searchable: false),
    expires_at: Field::DateTime,
    last_used_at: Field::DateTime,
    created_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p"),
    updated_at: Field::DateTime.with_options(format: "%B %-d, %Y at %l:%M %p"),
    login_blocks: Field::String.with_options(truncate: 200, searchable: false)
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    id
    user
    agent_type
    status
    last_used_at
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    user
    agent_type
    status
    login_blocks
    metadata
    expires_at
    last_used_at
    created_at
    updated_at
  ].freeze

  # No form - credentials are created via auth flow, not admin
  FORM_ATTRIBUTES = %i[
    user
    agent_type
    expires_at
  ].freeze

  COLLECTION_FILTERS = {
    claude_code: ->(resources) { resources.for_agent("claude_code") },
    cursor_cli: ->(resources) { resources.for_agent("cursor_cli") },
    codex: ->(resources) { resources.for_agent("codex") },
    gemini_cli: ->(resources) { resources.for_agent("gemini_cli") },
    antigravity_cli: ->(resources) { resources.for_agent("antigravity_cli") },
    grok: ->(resources) { resources.for_agent("grok") },
    kiro_cli: ->(resources) { resources.for_agent("kiro_cli") },
    copilot_cli: ->(resources) { resources.for_agent("copilot_cli") },
    opencode: ->(resources) { resources.for_agent("opencode") },
    active: ->(resources) { resources.where(status: :active) },
    error: ->(resources) { resources.where(status: :error) },
    expired: ->(resources) { resources.where("expires_at < ?", Time.current) }
  }.freeze

  def display_resource(credential)
    "#{credential.user&.email} - #{credential.agent_type}"
  end
end
