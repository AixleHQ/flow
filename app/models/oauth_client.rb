# frozen_string_literal: true

# "How to talk to an authorization server." One row per (issuer, client_id).
# source: "static" = materialized from Oauth::Providers registry (Settings-backed);
# "dcr" = RFC 7591 dynamic client registration; "cimd" = RFC "Client ID Metadata
# Document" (client_id is our hosted metadata-doc URL — no registration needed).
class OauthClient < ApplicationRecord
  include Encryptable

  encryption_key :oauth_key
  encrypted_column :encrypted_client_secret

  # Sources produced by MCP OAuth discovery (attacker-influenced endpoints — the
  # callback constrains signed client ids to these so a static client can't be
  # smuggled through the mcp: branch).
  DISCOVERED_SOURCES = %w[dcr cimd].freeze
  # Credentials an operator registered by hand at the provider, for an authorization
  # server that refuses to let us register ourselves. Scoped to one MCP server: these
  # credentials belong to whoever pasted them, and another tenant's users must never
  # authorize into that OAuth app.
  SOURCE_MANUAL = "manual"
  # What the MCP callback branch will accept. Still excludes "static", which is the
  # point of the constraint.
  MCP_SOURCES = (DISCOVERED_SOURCES + [ SOURCE_MANUAL ]).freeze

  has_many :oauth_credentials, dependent: :destroy
  belongs_to :mcp_server, optional: true
  # A company's own Google client (docs/design/google-personal-connections.md §5): manual,
  # and spent only on the connections of that company's people.
  belongs_to :integration, optional: true

  validates :client_id, :source, presence: true
  # A manual client is saved from a form, before any discovery has run, so it is the
  # one source that legitimately has no endpoints yet — MCP::OauthDiscoveryService
  # fills them in on the first connect. Every other source is born from discovery
  # and must arrive complete.
  validates :issuer, :authorization_endpoint, :token_endpoint, presence: true, unless: :manual?
  # Uniqueness follows the same split as the database indexes: shared clients are one
  # per (issuer, client_id), server-scoped ones are one per server.
  validates :client_id, uniqueness: { scope: :issuer }, unless: :manual?
  validate :manual_client_has_one_owner, if: :manual?
  validates :mcp_server_id, :integration_id, absence: true, unless: :manual?

  def manual? = source == SOURCE_MANUAL

  # Encrypted client secret (nil for public/PKCE-only clients).
  def client_secret=(val)
    self.encrypted_client_secret = val.present? ? encrypt_secret(val, column: "encrypted_client_secret") : nil
  end

  def client_secret
    decrypt_secret(encrypted_client_secret, column: "encrypted_client_secret")
  end

  # True when the token endpoint needs client_secret (confidential client).
  def confidential?
    encrypted_client_secret.present?
  end

  private

  def manual_client_has_one_owner
    return if mcp_server_id.present? ^ integration_id.present?

    errors.add(:base, "a manual client belongs to one MCP server or one integration")
  end
end
