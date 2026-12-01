# frozen_string_literal: true

# One email that reached an inbox, or one Flow sent from it: the journal behind
# Recent emails, the thread an agent reads, and the history threading resolves
# against (docs/design/email-triggers.md §10). Kept RETENTION, then swept.
class EmailMessage < ApplicationRecord
  extend Enumerize

  RETENTION = 90.days
  TEXT_LIMIT = 256.kilobytes
  DROP_REASONS = %w[disabled virus spam automatic own_message sender_not_allowed rate_limited].freeze
  INBOUND_STATUSES = %w[accepted dropped].freeze
  OUTBOUND_STATUSES = %w[sent delivered bounced complained].freeze

  belongs_to :email_inbox
  belongs_to :trigger_event, optional: true
  belongs_to :board_task, optional: true
  belongs_to :workflow_run, optional: true

  enumerize :direction, in: %i[in out]

  validates :message_id, presence: true, uniqueness: { scope: :email_inbox_id }
  validates :status, inclusion: { in: INBOUND_STATUSES + OUTBOUND_STATUSES }
  validates :drop_reason, inclusion: { in: DROP_REASONS }, allow_nil: true

  before_validation :truncate_text

  scope :inbound, -> { where(direction: "in") }
  scope :outbound, -> { where(direction: "out") }
  scope :accepted, -> { where(status: "accepted") }
  scope :in_thread, ->(inbox, thread_key) { where(email_inbox: inbox, thread_key: thread_key) }
  scope :expired, ->(now = Time.current) { where(created_at: ...(now - RETENTION)) }

  def inbound? = direction.to_s == "in"

  def participants
    ([ from_address ] + Array(to_addresses) + Array(cc_addresses)).compact_blank.map(&:downcase).uniq
  end

  private

  def truncate_text
    self.text = text.byteslice(0, TEXT_LIMIT).scrub("") if text && text.bytesize > TEXT_LIMIT
  end
end
