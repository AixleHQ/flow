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

  # An agency's own catalog (docs/design/agency-partners.md §6.5) is never listed
  # publicly, and only its staff open its templates.
  belongs_to :agency, optional: true

  scope :listed, -> { where(revoked_at: nil, agency_id: nil) }
  scope :visible_to, lambda { |user|
    staff_of = user ? AgencyMembership.active.where(user_id: user.id).select(:agency_id) : AgencyMembership.none.select(:agency_id)
    where(agency_id: nil).or(where(agency_id: staff_of))
  }

  def self.agency_namespace(agency) = "agency--#{agency.slug}"

  def revoked? = revoked_at.present?

  def identifier = "#{namespace}/#{slug}"

  def publisher = CatalogNamespace.find_by(name: namespace)

  def self.find_by_identifier(identifier)
    namespace, slug = identifier.to_s.split("/", 2)
    find_by(namespace: namespace, slug: slug, agency_id: nil) if slug.present?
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

  # Stored form of a package's files: bytes are base64 so binary files survive
  # the jsonb round trip, and each keeps the hash it was mirrored with.
  def self.serialize_files(package)
    package.files.to_h do |path, bytes|
      [ path, { "base64" => Base64.strict_encode64(bytes), "sha256" => Digest::SHA256.hexdigest(bytes), "size" => bytes.bytesize } ]
    end
  end
end
