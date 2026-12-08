# frozen_string_literal: true

# A person on an agency's staff (docs/design/agency-partners.md §4.2): their role
# in the agency, which of its clients they work in and with which role there.
# Their access inside each client is a delegated CompanyMembership that
# Agencies::AccessSync derives from this row.
class AgencyMembership < ApplicationRecord
  extend Enumerize

  INVITATION_VALID_FOR = 7.days

  belongs_to :agency
  belongs_to :user
  belongs_to :invited_by, class_name: "User", optional: true

  has_many :client_assignments, class_name: "AgencyClientAssignment", dependent: :destroy
  has_many :assigned_companies, through: :client_assignments, source: :company

  enumerize :role, in: %i[admin member], default: :member, predicates: true, scope: true
  enumerize :client_role, in: %i[viewer employee admin], default: :employee, predicates: { prefix: :client }
  enumerize :state, in: %i[invited active revoked], default: :invited, predicates: true, scope: true
  enumerize :position, in: CompanyMembership::POSITIONS

  validates :user_id, uniqueness: { scope: :agency_id, message: "is already on this agency's staff" }
  validates :preferred_agent_language, inclusion: { in: CompanyMembership::AGENT_LANGUAGES }
  validate :runtime_order_valid
  validate :keeps_an_admin, on: :update

  scope :active, -> { where(state: "active") }
  scope :invited, -> { where(state: "invited") }
  scope :not_revoked, -> { where.not(state: "revoked") }

  generates_token_for :invitation, expires_in: INVITATION_VALID_FOR do
    [ state, invited_at&.to_i ]
  end

  after_commit :sync_access, if: :access_changed?

  # The clients this person works in now: every live client for `all_clients`,
  # otherwise the ones they were given that are still attached.
  def client_company_ids
    return [] unless active? && agency.active?

    live = agency.attachments.live.pluck(:company_id)
    all_clients? ? live : live & client_assignments.pluck(:company_id)
  end

  def assign_clients!(company_ids)
    wanted = Array(company_ids).map(&:to_i).uniq & agency.attachments.live.pluck(:company_id)
    transaction do
      client_assignments.where.not(company_id: wanted).destroy_all
      (wanted - client_assignments.pluck(:company_id)).each { |id| client_assignments.create!(company_id: id) }
    end
    Agencies::AccessSync.for_membership(self)
  end

  def credentials_scope
    AgentCredential.where(user_id: user_id, agency_id: agency_id).order(created_at: :desc, id: :desc)
  end

  def credentials
    @credentials ||= Agents::RuntimeOrder.sort(credentials_scope.to_a, runtime_order)
  end

  def accept!
    update!(state: "active", accepted_at: Time.current)
  end

  def revoke!
    update!(state: "revoked")
  end

  def reinvite!(by:)
    update!(state: "invited", invited_at: Time.current, invited_by: by, accepted_at: nil)
  end

  def invitation_expired?
    invited? && invited_at.present? && invited_at <= INVITATION_VALID_FOR.ago
  end

  private

  def access_changed?
    (previous_changes.keys & %w[state client_role all_clients position preferred_agent_language runtime_order]).any? || destroyed?
  end

  def sync_access
    Agencies::AccessSync.for_agency(agency)
  end

  def runtime_order_valid
    unknown = runtime_order - CompanyMembership::AVAILABLE_AGENTS
    errors.add(:runtime_order, "contains unknown runtimes: #{unknown.join(', ')}") if unknown.any?
    errors.add(:runtime_order, "lists a runtime twice") if runtime_order.uniq.size != runtime_order.size
  end

  # An agency always keeps an active admin, or nobody could manage its staff.
  def keeps_an_admin
    was_admin = attribute_was(:role) == "admin" && attribute_was(:state) == "active"
    return unless was_admin
    return if admin? && active?
    return if agency.agency_memberships.active.where(role: "admin").where.not(id: id).exists?

    errors.add(:base, "An agency needs at least one active admin")
  end
end
