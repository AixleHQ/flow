# frozen_string_literal: true

# The approved binding between one Aixle company and one Azure DevOps
# organization, for service-principal mode.
#
# Why this is not an Integration: a successful app-only API call proves that
# THE APPLICATION can reach an organization, never that the requesting company
# owns that access. Knowing a tenant ID, an organization slug or the shared
# client ID is not authority. This row is the record of an operator having
# verified that authority out of band; every discovery, attachment, tool call
# and Git credential issuance checks it.
#
# It also holds the app-only access token cache. There is no refresh token in
# the client-credentials flow, so "renew" means "acquire again with the app
# credential" — see AzureDevops::AppTokenService, which owns every write to the
# token columns.
class AzureDevopsInstallation < ApplicationRecord
  include Encryptable

  encryption_key :integrations_key
  encrypted_column :encrypted_access_token
  extend Enumerize

  enumerize :status, in: %i[inactive active error], default: :inactive, predicates: true, scope: true
  # shared_app: Aixle's multi-tenant Entra app. federated: the customer's own app,
  # which trusts this deployment as an OIDC issuer.
  enumerize :credential_kind, in: %i[shared_app federated], default: :shared_app, predicates: true, scope: true

  belongs_to :company
  belongs_to :approved_by, class_name: "User", optional: true
  has_many :integrations, dependent: :restrict_with_error

  validates :tenant_id, presence: true
  validates :client_id, presence: true
  validates :organization_slug, presence: true
  validates :app_config_key, presence: true, unless: :federated?
  validates :app_config_key, absence: true, if: :federated?
  validate :azure_identity_is_immutable, on: :update
  validate :allowed_project_ids_are_guids

  scope :for_company, ->(company) { where(company: company) }
  scope :active, -> { where(status: "active") }

  # Azure organization slugs are `[A-Za-z0-9][A-Za-z0-9-]*` — the value goes
  # into a URL path we build, so it is validated rather than escaped away.
  ORGANIZATION_SLUG = /\A[A-Za-z0-9][A-Za-z0-9-]{0,62}\z/
  GUID = /\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/

  validates :organization_slug, format: { with: ORGANIZATION_SLUG, message: "is not a valid Azure organization name" }
  validates :tenant_id, format: { with: GUID, message: "must be a tenant GUID" }

  def organization_url
    "#{AzureDevops::AppConfig.api_host}/#{organization_slug}"
  end

  # What the customer's federated credential must name as its subject.
  def federated_subject
    AzureDevops::FederatedSubject.for(company)
  end

  # Approved scope is an allowlist with no "unrestricted" state: an empty list
  # means no projects are reachable, which is why discovery intersects it with
  # what Azure returns rather than falling back to everything Azure allows.
  def approved_project?(project_id)
    project_id.present? && allowed_project_ids.include?(project_id.to_s)
  end

  def approve!(user:, project_ids:)
    update!(
      approved_by: user,
      approved_at: Time.current,
      allowed_project_ids: Array(project_ids).map(&:to_s).uniq
    )
  end

  # ----- Token cache (written only by AzureDevops::AppTokenService) -----

  # A cache: an entry that cannot be read is a miss, and the service mints anew.
  def cached_access_token
    decrypt_secret(encrypted_access_token, column: "encrypted_access_token")
  rescue Encryptable::DecryptionError => e
    Rails.logger.warn("[AzureDevopsInstallation] #{e.message}; treating the cached token as absent")
    nil
  end

  def cached_access_token=(value)
    self.encrypted_access_token = value.present? ? encrypt_secret(value.to_s, column: "encrypted_access_token") : nil
  end

  # A cache entry is only usable for the exact credential generation and
  # resource it was minted under. Rotating the app certificate or changing the
  # Azure resource invalidates every entry without a sweep.
  def token_usable?(generation:, resource:, skew: 0)
    return false if encrypted_access_token.blank? || token_expires_at.blank?
    return false if token_credential_generation.to_s != generation.to_s
    return false if token_resource.to_s != resource.to_s

    token_expires_at > Time.current + skew
  end

  def clear_token_cache!
    update_columns(
      encrypted_access_token: nil,
      token_expires_at: nil,
      token_credential_generation: nil,
      token_resource: nil,
      updated_at: Time.current
    )
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[organization_slug tenant_id status created_at updated_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[company approved_by]
  end

  private


  # Ownership and Azure identity are what the authorization check reads. If they
  # could move while project integrations point here, an approved binding to one
  # organization would quietly become a binding to another.
  #
  # A federated installation is the one exception for the app itself: the
  # customer owns that app and may delete and recreate it, which gives it a new
  # client id and service principal, and an organization on Aixle's app may move
  # to the customer's own (never back). The binding to the organization does not
  # move, and the caller re-verifies the new app before saving.
  def azure_identity_is_immutable
    immutable = %w[company_id tenant_id organization_slug]
    immutable << "client_id" unless federated?
    immutable.each do |attr|
      errors.add(attr, "cannot change on an existing installation") if public_send(:"#{attr}_changed?")
    end
    if credential_kind_changed? && !(credential_kind_was.to_s == "shared_app" && federated?)
      errors.add(:credential_kind, "can only change from Aixle's app to the customer's own")
    end

    # These two start null and are filled in by verification; they may be SET
    # once, never rewritten.
    rewritable = federated? && client_id_changed?
    %w[organization_id service_principal_object_id].each do |attr|
      was = public_send(:"#{attr}_was")
      next if rewritable && attr == "service_principal_object_id"

      errors.add(attr, "is verified and cannot change") if public_send(:"#{attr}_changed?") && was.present?
    end
  end

  def allowed_project_ids_are_guids
    bad = Array(allowed_project_ids).reject { |id| id.to_s.match?(GUID) }
    return if bad.empty?

    errors.add(:allowed_project_ids, "must be Azure project GUIDs")
  end
end
