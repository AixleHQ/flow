# frozen_string_literal: true

# A role of a project's Google Workspace & Cloud integration (docs/design/google-integration.md
# §7.1): a customer's service account a workflow step acts as, reached through Workload
# Identity Federation with no key. `name` is what the step passes to `aixle-google-token --role`.
class GoogleRole < ApplicationRecord
  NAME_FORMAT = AwsOidcRole::NAME_FORMAT
  KINDS = %w[service_account].freeze
  SCOPE_PREFIX = "https://www.googleapis.com/auth/"
  SCOPE_FORMAT = %r{\Ahttps://www\.googleapis\.com/auth/[a-z0-9._-]+\z}
  DEFAULT_SCOPES = [ "#{SCOPE_PREFIX}cloud-platform" ].freeze
  SERVICE_ACCOUNT_FORMAT = /\A[a-z][a-z0-9-]{4,28}[a-z0-9]@[a-z][a-z0-9-]{4,28}[a-z0-9]\.iam\.gserviceaccount\.com\z/
  PROVIDER_FORMAT = %r{\Aprojects/(\d+)/locations/global/workloadIdentityPools/([a-z0-9-]{4,32})/providers/([a-z0-9-]{4,32})\z}
  # What Google's console and gcloud print in front of a provider's resource name.
  PROVIDER_PREFIXES = %w[//iam.googleapis.com/ https://iam.googleapis.com/].freeze
  LIFETIMES = (900..3600)

  belongs_to :integration
  belongs_to :created_by, class_name: "User", optional: true

  before_validation :normalize

  validates :name, presence: true, format: { with: NAME_FORMAT, message: "use lowercase letters, digits and dashes" },
                   uniqueness: { scope: :integration_id }
  validates :kind, inclusion: { in: KINDS }
  validates :workload_identity_provider, presence: true,
                                         format: { with: PROVIDER_FORMAT,
                                                   message: "must be projects/<number>/locations/global/" \
                                                            "workloadIdentityPools/<pool>/providers/<provider>" }
  validates :service_account_email, presence: true,
                                    format: { with: SERVICE_ACCOUNT_FORMAT,
                                              message: "must be a service account email ending in " \
                                                       ".iam.gserviceaccount.com" }
  validates :token_lifetime_seconds, inclusion: { in: LIFETIMES, message: "must be between 900 and 3600 seconds" }
  validate :scopes_are_google_scopes
  validate :integration_is_google

  scope :for_project, lambda { |project|
    joins(:integration).where(integrations: { project_id: project.id, provider: "google" })
  }

  def project
    integration.project
  end

  def account_email
    service_account_email
  end

  # The provider's default allowed audience, which is what the spike exchanged against
  # (docs/design/google-integration.md §5.2).
  def audience
    "https://iam.googleapis.com/#{workload_identity_provider}"
  end

  def gcp_project_number
    workload_identity_provider.to_s[PROVIDER_FORMAT, 1]
  end

  def pool_id
    workload_identity_provider.to_s[PROVIDER_FORMAT, 2]
  end

  # The IAM members a binding on the service account names (docs/design/google-integration.md
  # §5.3): one caller by its token's subject, or every caller whose token maps an attribute
  # to a value.
  def principal(subject)
    "principal://#{pool_resource}/subject/#{subject}"
  end

  def principal_set(attribute, value)
    "principalSet://#{pool_resource}/attribute.#{attribute}/#{value}"
  end

  private

  def pool_resource
    "iam.googleapis.com/projects/#{gcp_project_number}/locations/global/workloadIdentityPools/#{pool_id}"
  end

  def normalize
    provider = workload_identity_provider.to_s.strip
    PROVIDER_PREFIXES.each { |prefix| provider = provider.delete_prefix(prefix) }
    self.workload_identity_provider = provider.presence
    self.service_account_email = service_account_email.to_s.strip.downcase.presence
    self.scopes = Array(scopes).map { |scope| expand_scope(scope.to_s.strip) }.compact_blank.uniq
  end

  # `drive` and `https://www.googleapis.com/auth/drive` are the same scope; the short form
  # is what people type.
  def expand_scope(scope)
    return scope if scope.blank? || scope.start_with?("https://")

    "#{SCOPE_PREFIX}#{scope}"
  end

  def scopes_are_google_scopes
    return errors.add(:scopes, "pick at least one") if scopes.empty?

    bad = scopes.reject { |scope| scope.match?(SCOPE_FORMAT) }
    errors.add(:scopes, "#{bad.to_sentence} is not a Google OAuth scope") if bad.any?
  end

  def integration_is_google
    errors.add(:integration, "must be a Google Workspace & Cloud integration") unless integration&.google?
  end
end
