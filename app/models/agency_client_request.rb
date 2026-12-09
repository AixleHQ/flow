# frozen_string_literal: true

# How a workspace becomes an agency's (docs/design/agency-partners.md §5):
#
# - a *proposal* names a workspace that does not exist yet and the address of its
#   first admin, who creates it from a signed link (§5.1);
# - a *request* asks an existing workspace's admins to accept the agency (§5.2).
#   A workspace already paying us then waits for an operator (§5.3). A request
#   to an address that administers no workspace has no company: it reaches
#   nobody and only expires (Agencies::ClientRequests.ask).
class AgencyClientRequest < ApplicationRecord
  extend Enumerize

  VALID_FOR = 14.days
  OPEN_STATES = %w[pending awaiting_approval].freeze

  belongs_to :agency
  belongs_to :company, optional: true
  belongs_to :requested_by, class_name: "User", optional: true
  belongs_to :answered_by, class_name: "User", optional: true
  belongs_to :approved_by, class_name: "User", optional: true

  enumerize :kind, in: %i[proposal request], predicates: true, scope: true
  enumerize :state, in: %i[pending awaiting_approval completed declined rejected expired withdrawn],
                    default: :pending, predicates: true, scope: true

  validates :email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :workspace_name, presence: true, length: { maximum: 100 }, if: :proposal?

  before_validation :normalize_email
  before_validation :set_expiry, on: :create

  scope :open, -> { where(state: OPEN_STATES) }
  scope :awaiting_operator, -> { where(state: "awaiting_approval").order(:answered_at) }
  scope :due_to_expire, -> { where(state: "pending").where(expires_at: ..Time.current) }

  generates_token_for :proposal, expires_in: VALID_FOR do
    [ state ]
  end

  def open? = state.in?(OPEN_STATES)

  def expired_now?
    pending? && expires_at <= Time.current
  end

  # A client admin accepts the agency. A workspace already paying us waits for an
  # operator; any other is attached at once. Returns the attachment, or nil.
  def accept!(by:)
    with_lock do
      raise_unless_answerable!
      update!(answered_by: by, answered_at: Time.current, state: "awaiting_approval")
    end
    if Agencies::Approval.needed?(company)
      Notifications.resolve("agency.request_received", subject: self, by: by, resolution: "accepted")
      return nil
    end

    complete!(approved_by: nil)
  end

  def decline!(by:)
    with_lock do
      raise_unless_answerable!
      update!(answered_by: by, answered_at: Time.current, state: "declined")
    end
    Notifications.resolve("agency.request_received", subject: self, by: by, resolution: "declined")
    AgencyMailer.request_answered(self).deliver_later
  end

  # An operator lets an accepted request through.
  def approve!(by:)
    complete!(approved_by: by)
  end

  def reject!(by:)
    with_lock do
      raise_unless_state!("awaiting_approval")
      update!(state: "rejected", approved_by: by, approved_at: Time.current)
    end
    AgencyMailer.request_answered(self).deliver_later
  end

  def withdraw!
    with_lock do
      next unless open?

      update!(state: "withdrawn")
    end
    Notifications.resolve("agency.request_received", subject: self, resolution: "withdrawn") if request?
  end

  def expire!
    with_lock do
      next unless pending?

      update!(state: "expired")
    end
    Notifications.resolve("agency.request_received", subject: self, resolution: "expired") if request?
  end

  # The client confirmed a proposal: the workspace exists now and starts attached.
  def fulfil_proposal!(company, owner:)
    with_lock do
      raise_unless_answerable!
      update!(company: company, state: "completed", answered_at: Time.current, answered_by: owner)
    end
    AgencyAttachment.start!(agency: agency, company: company, source: "proposed_by_agency")
  end

  private

  def complete!(approved_by:)
    attachment = nil
    transaction do
      lock!
      raise_unless_state!("awaiting_approval")
      update!(state: "completed", approved_by: approved_by, approved_at: (Time.current if approved_by))
      attachment = AgencyAttachment.start!(agency: agency, company: company, source: "requested_by_agency",
                                           approved_by: approved_by)
    end
    Notifications.resolve("agency.request_received", subject: self, by: answered_by, resolution: "accepted")
    AgencyMailer.request_answered(self).deliver_later
    attachment
  end

  def raise_unless_answerable!
    raise_unless_state!("pending")
    return unless expires_at <= Time.current

    errors.add(:base, "This request has expired")
    raise ActiveRecord::RecordInvalid, self
  end

  def raise_unless_state!(state)
    return if self.state == state

    errors.add(:base, "This request is #{self.state.to_s.humanize(capitalize: false)}")
    raise ActiveRecord::RecordInvalid, self
  end

  def normalize_email
    self.email = email.to_s.strip.downcase.presence
  end

  def set_expiry
    self.expires_at ||= VALID_FOR.from_now
  end
end
