# frozen_string_literal: true

# CatalogTemplate — this installation's mirror of one template from the public
# templates repository (Templates::CatalogSync). Global, not tenant data.
#
# The row IS the reviewed package: installs read `definition` and `files` from
# here and never fetch anything live, so what gets installed is what was merged
# at `commit_sha` (design D17).
class CatalogTemplate < ApplicationRecord
  validates :namespace, :slug, presence: true
  validates :slug, uniqueness: { scope: :namespace }
  validates :name, :commit_sha, :package_digest, :synced_at, presence: true
  validates :version, :format_version, numericality: { only_integer: true, greater_than: 0 }
  validates :kind, inclusion: { in: Templates::Package::KINDS }

  # An agency's own catalog (docs/design/agency-partners.md §6.5) and a company's
  # (docs/design/company-templates.md) are never listed publicly: only the agency's
  # staff, or the company's members, open their templates.
  belongs_to :agency, optional: true
  belongs_to :company, optional: true
  belongs_to :published_by, class_name: "User", optional: true
  belongs_to :source_project, class_name: "Project", optional: true

  validate :one_owner

  # Templates::CatalogSync revokes every public row the repository no longer holds, so
  # a company's or an agency's row must never be in this scope.
  scope :community, -> { where(agency_id: nil, company_id: nil) }
  scope :listed, -> { community.where(revoked_at: nil) }
  scope :of_company, ->(company) { where(company_id: company.id) }
  scope :visible_to, lambda { |user|
    staff_of = user ? AgencyMembership.active.where(user_id: user.id).select(:agency_id) : AgencyMembership.none.select(:agency_id)
    member_of = user ? CompanyMembership.active.where(user_id: user.id).select(:company_id) : CompanyMembership.none.select(:company_id)
    community.or(where(agency_id: staff_of)).or(where(company_id: member_of))
  }

  def self.agency_namespace(agency) = "agency--#{agency.slug}"
  def self.company_namespace(company) = "company--#{company.slug}"

  def community? = agency_id.nil? && company_id.nil?

  def source
    if company_id then "company"
    elsif agency_id then "agency"
    else "community"
    end
  end

  def revoked? = revoked_at.present?

  # A company's template is withdrawn by its publisher, the owner of the project it came
  # from, or an admin of the company (docs/design/company-templates.md §5.5).
  def withdrawable_by?(user)
    return false if company_id.nil? || revoked? || user.nil?

    membership = CompanyMembership.active.find_by(company_id: company_id, user_id: user.id)
    return false if membership.nil? || membership.viewer?

    published_by_id == user.id || source_project&.owner_id == user.id || membership.admin?
  end

  def identifier = "#{namespace}/#{slug}"

  def publisher = CatalogNamespace.find_by(name: namespace)

  def self.find_by_identifier(identifier)
    namespace, slug = identifier.to_s.split("/", 2)
    community.find_by(namespace: namespace, slug: slug) if slug.present?
  end

  # A public template, or one of a company the user works in. An agency's templates are
  # installed from its console, never by identifier.
  def self.find_for(identifier, user)
    namespace, slug = identifier.to_s.split("/", 2)
    visible_to(user).where(agency_id: nil).find_by(namespace: namespace, slug: slug) if slug.present?
  end

  # Copies a validated package into this row, as mirrored at `commit_sha`.
  def assign_package(package, commit_sha:, synced_at: Time.current)
    assign_attributes(
      namespace: package.namespace, slug: package.slug, version: package.version, name: package.name,
      summary: package.definition["summary"], kind: package.kind,
      categories: Array(package.definition["categories"]),
      format_version: package.definition["format_version"],
      definition: package.definition, files: self.class.serialize_files(package),
      readme: package.readme, setup_markdown: package.setup_markdown,
      commit_sha: commit_sha, package_digest: package.digest,
      installable: package.definition["format_version"] == Templates::Package::FORMAT_VERSION,
      synced_at: synced_at
    )
    self
  end

  def to_package
    Templates::Package.new(
      definition: definition,
      files: files.transform_values { |file| Base64.strict_decode64(file.fetch("base64")) }
    )
  end

  def one_owner
    errors.add(:base, "A template belongs to an agency or a company, not both") if agency_id && company_id
  end

  # Stored form of a package's files: bytes are base64 so binary files survive
  # the jsonb round trip, and each keeps the hash it was mirrored with.
  def self.serialize_files(package)
    package.files.to_h do |path, bytes|
      [ path, { "base64" => Base64.strict_encode64(bytes), "sha256" => Digest::SHA256.hexdigest(bytes), "size" => bytes.bytesize } ]
    end
  end
end
