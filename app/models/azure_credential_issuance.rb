# frozen_string_literal: true

# One row per signed assertion or Entra access token handed to a session
# (docs/design/cloud-access-integration.md §4.3). It is the Activity list, the cache a second
# request within the credential's life is answered from, and the source of the values the
# session's log redaction masks, so the credential is kept, encrypted. `resource` is blank for an
# assertion.
class AzureCredentialIssuance < ApplicationRecord
  include Encryptable

  encryption_key :integrations_key
  encrypted_column :encrypted_credential

  belongs_to :azure_role, optional: true
  belongs_to :project
  belongs_to :terminal_session, optional: true
  belongs_to :step_run, optional: true
  belongs_to :user, optional: true

  validates :role_name, :tenant_id, :client_id, :encrypted_credential, :expires_at, presence: true

  self.filter_attributes += [ :encrypted_credential ]

  scope :for_session, ->(session) { where(terminal_session_id: session.id) }

  def readonly?
    persisted? || super
  end

  def self.secret_values_for(session)
    for_session(session).filter_map do |issuance|
      issuance.credential
    rescue Encryptable::DecryptionError
      nil
    end.compact_blank
  end

  def credential=(value)
    self.encrypted_credential = encrypt_secret(value.to_s, column: "encrypted_credential")
  end

  def credential
    decrypt_secret(encrypted_credential, column: "encrypted_credential")
  end

  def assertion?
    resource.blank?
  end
end
