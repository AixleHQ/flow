# frozen_string_literal: true

# One row per Google access token handed to a session (docs/design/google-integration.md
# §7.3). It is the integration's activity log, the cache a second request within the
# token's life is answered from, and the source of the values the session's log
# redaction masks, so the token is kept, encrypted.
class GoogleCredentialIssuance < ApplicationRecord
  include Encryptable

  encryption_key :integrations_key
  encrypted_column :encrypted_access_token

  belongs_to :google_role, optional: true
  belongs_to :project
  belongs_to :terminal_session, optional: true
  belongs_to :step_run, optional: true
  belongs_to :user, optional: true

  validates :role_name, :kind, :account_email, :encrypted_access_token, :expires_at, presence: true

  self.filter_attributes += [ :encrypted_access_token ]

  scope :for_session, ->(session) { where(terminal_session_id: session.id) }

  def readonly?
    persisted? || super
  end

  def self.secret_values_for(session)
    for_session(session).filter_map do |issuance|
      issuance.access_token
    rescue Encryptable::DecryptionError
      nil
    end.compact_blank
  end

  def access_token=(token)
    self.encrypted_access_token = encrypt_secret(token.to_s, column: "encrypted_access_token")
  end

  def access_token
    decrypt_secret(encrypted_access_token, column: "encrypted_access_token")
  end
end
