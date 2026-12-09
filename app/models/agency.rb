# frozen_string_literal: true

# A partner that brings workspaces and whose people work inside them
# (docs/design/agency-partners.md). Not a tenant: it runs nothing and is billed
# for nothing; its own work happens in an ordinary workspace.
class Agency < ApplicationRecord
  extend Enumerize

  SLUG_FORMAT = /\A[a-z0-9](?:[a-z0-9-]{0,48}[a-z0-9])?\z/

  belongs_to :created_by, class_name: "User", optional: true

  has_many :agency_memberships, dependent: :destroy
  has_many :attachments, class_name: "AgencyAttachment", dependent: :destroy
  has_many :client_requests, class_name: "AgencyClientRequest", dependent: :destroy
  has_many :own_workspaces, class_name: "AgencyOwnWorkspace", dependent: :destroy
  has_many :own_companies, through: :own_workspaces, source: :company
  has_many :agent_credentials, dependent: :destroy
  # Delegated rows inside the clients. Kept by Agencies::AccessSync, never by hand.
  has_many :company_memberships, dependent: :restrict_with_error

  enumerize :state, in: %i[active suspended terminated], default: :active, predicates: true, scope: true

  validates :name, presence: true, length: { maximum: 100 }
  validates :slug, presence: true, uniqueness: true, format: { with: SLUG_FORMAT }
  validates :contact_email, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_blank: true

  before_validation :generate_slug, on: :create

  scope :by_name, -> { order(Arel.sql("lower(agencies.name)")) }

  def to_param = slug

  # The companies attached to the agency now.
  def clients
    Company.where(id: attachments.live.select(:company_id))
  end

  def client?(company)
    attachments.live.exists?(company_id: company.id)
  end

  def staff
    agency_memberships.where(state: %w[invited active])
  end

  def admin?(user)
    agency_memberships.active.exists?(user_id: user&.id, role: "admin")
  end

  # What a person may do in the console: the membership, or nil.
  def active_membership_for(user)
    return nil unless user

    agency_memberships.active.find_by(user_id: user.id)
  end

  def suspend! = transition_to!("suspended")
  def reactivate! = transition_to!("active")

  # Ends every attachment, then every delegated membership with them.
  def terminate!(by:)
    transaction do
      attachments.live.find_each { |attachment| attachment.end!(reason: "agency_terminated", by: by, sync: false) }
      client_requests.open.find_each(&:withdraw!)
      update!(state: "terminated")
    end
    Agencies::AccessSync.for_agency(self)
  end

  private

  def transition_to!(state)
    return if self.state == state

    if terminated?
      errors.add(:state, "of a terminated agency cannot change")
      raise ActiveRecord::RecordInvalid, self
    end

    update!(state: state)
    Agencies::AccessSync.for_agency(self)
  end

  def generate_slug
    return if slug.present?

    base = name.to_s.parameterize.first(48).delete_suffix("-").presence || "agency"
    self.slug = base
    counter = 2
    while Agency.exists?(slug: slug)
      self.slug = "#{base}-#{counter}"
      counter += 1
    end
  end
end
