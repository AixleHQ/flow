# frozen_string_literal: true

# A normalized, persisted record that "something happened" — the single shape
# every trigger source collapses into (CloudEvents-style attribute model). It
# doubles as the TRANSACTIONAL OUTBOX: internal producers persist an event as
# relay_state "pending" inside the same transaction as their domain write, and
# OutboxRelay sweeps anything left pending past a grace window (a crash victim).
# See TriggerEngine for how events are produced and dispatched to workflows.
class TriggerEvent < ApplicationRecord
  belongs_to :project, optional: true
  belongs_to :company, optional: true
  belongs_to :board_task, optional: true
  belongs_to :actor, class_name: "User", optional: true
  has_many :trigger_dispatches, dependent: :destroy

  validates :event_type, presence: true

  # Relay lifecycle: pending → dispatching (claimed) → dispatched (done) |
  # failed (gave up after retries). relay_claimed_at is when a router or the relay
  # last took the row, as on WorkflowRun; next_attempt_at is when a failed row may
  # be tried again. A "dispatching" row whose claim is older than RELAY_LEASE lost
  # its router to a crash.
  RELAY_STATES = %w[pending dispatching dispatched failed].freeze
  # How long to let the inline dispatch finish before the relay treats a
  # pending event as a crash victim and sweeps it.
  RELAY_GRACE = 2.minutes
  # How long a claim keeps other routers off the row: longer than the relay
  # activity's 300 s start_to_close_timeout (OutboxRelayWorkflow). Nothing stops
  # a router at its lease (Temporal does not stop an activity that sends no
  # heartbeat), so one that runs past it may see the event routed again: workflow
  # launches are deduplicated, chat replies are claimed before they are sent, and
  # only the router still holding the claim finishes the event.
  RELAY_LEASE = 6.minutes
  # Failed attempts wait 1, 2, 4 … minutes, at most an hour, before the next.
  RELAY_BACKOFF_BASE = 1.minute
  RELAY_BACKOFF_MAX = 1.hour
  # Stop re-dispatching an event whose routing keeps RAISING, so one poison event
  # can't churn forever. With the backoff above, the last attempt comes about
  # 24 h after the first failure.
  RELAY_MAX_ATTEMPTS = 30

  # The wait after the given number of failed attempts.
  def self.relay_backoff(attempts)
    [ RELAY_BACKOFF_BASE * (2**(attempts - 1).clamp(0, 30)), RELAY_BACKOFF_MAX ].min
  end

  # event_type conventions (reverse-DNS-ish):
  #   board.column.auto_triggered   — task entered a column with an auto binding
  #   board.task.gate_resolved      — a gate resolved (or was removed)
  #   workflow.manual_requested     — user pressed the manual trigger button
  #   chat.message                  — inbound chat message (Slack, Teams) via its receiver
  #   webhook.received              — generic inbound webhook via the gateway
  scope :recent, -> { order(created_at: :desc) }

  # Unfinished events the relay may take now: past the grace window, not held by
  # a live claim, and not waiting out a backoff. Events that never failed come
  # first, then failed ones by their next attempt, so events in backoff wait
  # behind newer ones instead of filling every sweep.
  scope :due_for_relay, ->(now = Time.current) {
    where(relay_state: %w[pending dispatching])
      .where(created_at: ..(now - RELAY_GRACE))
      .where("relay_claimed_at IS NULL OR relay_claimed_at <= ?", now - RELAY_LEASE)
      .where("next_attempt_at IS NULL OR next_attempt_at <= ?", now)
      .order(Arel.sql("next_attempt_at ASC NULLS FIRST"), :id)
  }
  # Events the relay should (re)dispatch.
  scope :stuck_for_relay, ->(now = Time.current) { due_for_relay(now).where(relay_attempts: ...RELAY_MAX_ATTEMPTS) }
  # Events out of attempts that no router finished, such as those left over
  # when RELAY_MAX_ATTEMPTS is lowered.
  scope :exhausted_for_relay, ->(now = Time.current) { due_for_relay(now).where(relay_attempts: RELAY_MAX_ATTEMPTS..) }
end
