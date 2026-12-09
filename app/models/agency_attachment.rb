# frozen_string_literal: true

# A workspace belonging to an agency for a span of time (docs/design/agency-partners.md
# §4.3). The offline commission is computed from these spans, so a row is never
# rewritten: a move ends one and starts another.
class AgencyAttachment < ApplicationRecord
  extend Enumerize

  ENDED_REASONS = %w[released_by_agency ended_by_operator moved agency_terminated].freeze

  belongs_to :agency
  belongs_to :company
  belongs_to :approved_by, class_name: "User", optional: true
  belongs_to :ended_by, class_name: "User", optional: true

  enumerize :source, in: %i[proposed_by_agency requested_by_agency operator], scope: true

  validates :starts_at, presence: true
  validates :ended_reason, inclusion: { in: ENDED_REASONS }, allow_nil: true
  validate :one_live_per_company, on: :create
  validate :starts_after_the_last_one_ended, on: :create
  validate :agency_takes_clients, on: :create
  validate :not_the_agencys_own_workspace, on: :create

  scope :live, -> { where(ends_at: nil) }
  scope :overlapping, ->(from, to) { where(starts_at: ...to).where("ends_at IS NULL OR ends_at > ?", from) }

  def live? = ends_at.nil?

  # The attachment ends now, and so does every delegated membership in the workspace.
  def end!(reason:, by: nil, at: Time.current, sync: true)
    return false unless live?

    update!(ends_at: at, ended_reason: reason, ended_by: by)
    Agencies::AccessSync.for_agency(agency) if sync
    Notifications.publish("agency.attachment_ended", subject: self, company: company, actor: by)
    true
  end

  # The client moves to another agency: one span ends, the next starts at the same instant.
  def self.move!(company, to:, by:)
    now = Time.current
    transaction do
      current = live.lock.find_by(company_id: company.id)
      current&.end!(reason: "moved", by: by, at: now, sync: false)
      attachment = create!(agency: to, company: company, starts_at: now, source: "operator", approved_by: by)
      [ current, attachment ]
    end.tap do |previous, attachment|
      Agencies::AccessSync.for_agency(previous.agency) if previous
      Agencies::AccessSync.for_agency(attachment.agency)
    end.last
  end

  # Starts a live attachment and lets the agency's people in.
  def self.start!(agency:, company:, source:, approved_by: nil)
    attachment = create!(agency: agency, company: company, starts_at: Time.current, source: source,
                         approved_by: approved_by)
    Agencies::AccessSync.for_agency(agency)
    Notifications.publish("agency.attachment_started", subject: attachment, company: company, actor: approved_by)
    attachment
  end

  private

  def one_live_per_company
    return unless company_id && AgencyAttachment.live.where(company_id: company_id).where.not(id: id).exists?

    errors.add(:company, "is already attached to an agency")
  end

  def starts_after_the_last_one_ended
    last_end = AgencyAttachment.where(company_id: company_id).where.not(ends_at: nil).maximum(:ends_at)
    return if last_end.nil? || starts_at.nil? || starts_at >= last_end

    errors.add(:starts_at, "is before the previous attachment ended")
  end

  def agency_takes_clients
    errors.add(:agency, "is not active") if agency && !agency.active?
  end

  def not_the_agencys_own_workspace
    return unless company_id && AgencyOwnWorkspace.exists?(company_id: company_id)

    errors.add(:company, "is an agency's own workspace")
  end
end
