# frozen_string_literal: true

# A role of a project's Cloud access integration for Azure (docs/design/cloud-access-integration.md
# §4): an Entra identity the customer owns, an app registration or a user-assigned managed identity,
# that trusts the project's issuer through a federated identity credential. `name` is what the step
# passes to `aixle-azure-token --role`.
class AzureRole < ApplicationRecord
  NAME_FORMAT = AwsOidcRole::NAME_FORMAT
  KINDS = %w[app_registration managed_identity].freeze
  GUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  LIFETIMES = (900..3600)
  AUDIENCE = "api://AzureADTokenExchange"

  # The columns are uuid, and Rails casts a string that is not a UUID to nil: read as strings,
  # a mistyped ID fails its format check instead of passing as blank or as no subscription.
  attribute :tenant_id, :string
  attribute :client_id, :string
  attribute :subscription_id, :string

  belongs_to :integration
  belongs_to :created_by, class_name: "User", optional: true

  before_validation :normalize

  validates :name, presence: true, format: { with: NAME_FORMAT, message: "use lowercase letters, digits and dashes" },
                   uniqueness: { scope: :integration_id }
  validates :kind, inclusion: { in: KINDS }
  validates :tenant_id, presence: true, format: { with: GUID, message: "must be the directory (tenant) ID, a GUID" }
  validates :client_id, presence: true, format: { with: GUID, message: "must be the application (client) ID, a GUID" }
  validates :subscription_id, format: { with: GUID, message: "must be a subscription ID, a GUID" }, allow_nil: true
  validates :token_lifetime_seconds, inclusion: { in: LIFETIMES, message: "must be between 900 and 3600 seconds" }
  validate :integration_is_cloud_access

  scope :for_project, lambda { |project|
    joins(:integration).where(integrations: { project_id: project.id, provider: "cloud_access" })
  }

  def project
    integration.project
  end

  # Entra matches a federated credential's subject exactly, so one per role serves every step
  # the role is attached to (docs/design/cloud-access-integration.md §4.1).
  def subject
    "azure-role:#{id}"
  end

  private

  def normalize
    %i[tenant_id client_id subscription_id].each do |attribute|
      self[attribute] = self[attribute].to_s.strip.downcase.presence
    end
  end

  def integration_is_cloud_access
    errors.add(:integration, "must be a Cloud access integration") unless integration&.cloud_access?
  end
end
