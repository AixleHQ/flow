# frozen_string_literal: true

# The relay side of the transactional outbox. Internal producers record trigger
# events as relay_state "pending" inside the same transaction as their domain
# write and then dispatch them inline. If a process dies after the commit but
# before/while dispatching, the event is left "pending"; this relay — driven by a
# Temporal cron (see OutboxRelayWorkflow) — sweeps anything stuck past the grace
# window and dispatches it. Delivery is at-least-once; TriggerEngine.dispatch_pending
# is idempotent (TriggerDispatch dedup), so a re-dispatch never double-launches,
# and a chat message is answered at most once.
class OutboxRelay
  # Cap per sweep so one cron tick does a bounded amount of work. Kept small so a
  # full drain (each event may make a Temporal RPC) finishes well inside the
  # activity timeout; a backlog drains over successive minutely ticks.
  DEFAULT_LIMIT = 50

  class << self
    # Sweep stuck events and dispatch each. The claim stamps relay_claimed_at on
    # the rows it takes, under FOR UPDATE SKIP LOCKED, as WorkflowRunRelay does,
    # so a concurrent drainer (an activity retry after a timeout) passes them
    # over; the row locks are released before dispatching, since the external
    # WorkflowService.start call must not run while holding them. Each event is
    # then routed only by whoever moves it from pending to dispatching
    # (TriggerEngine.dispatch_pending).
    # Returns { swept:, dispatched:, retired: } counts.
    def drain(limit: DEFAULT_LIMIT, now: Time.current)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      retired = retire_exhausted(limit: limit, now: now)
      event_ids = claim_ids(limit: limit, now: now)
      dispatched = 0

      event_ids.each do |id|
        event = TriggerEvent.find_by(id: id)
        next if event.nil?

        runs = TriggerEngine.dispatch_pending(event)
        dispatched += 1 if event.reload.relay_state == "dispatched"
        Rails.logger.info("[OutboxRelay] event ##{id} → #{event.relay_state} (#{runs.size} run(s))")
      end

      elapsed = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(2)
      # Warn if a sweep approaches the lease: past it, another drainer may take
      # the events this one has not reached yet, and the limit needs tuning.
      level = elapsed > TriggerEvent::RELAY_LEASE.to_i * 0.5 ? :warn : :info
      Rails.logger.send(level, "[OutboxRelay] swept=#{event_ids.size} dispatched=#{dispatched} retired=#{retired} in #{elapsed}s")

      { swept: event_ids.size, dispatched: dispatched, retired: retired, elapsed: elapsed }
    end

    private

    # Out of attempts but never marked failed: nothing else would ever finish
    # them, and their chat file links would stay.
    def retire_exhausted(limit:, now:)
      TriggerEvent.exhausted_for_relay(now).limit(limit).to_a.count do |event|
        TriggerEvent.where(id: event.id, relay_state: event.relay_state, updated_at: event.updated_at)
                    .update_all(relay_state: "failed", updated_at: now, **Chat.scrubbed_attributes(event)) == 1
      end
    end

    # A stuck "dispatching" row goes back to pending here: its router is gone,
    # and dispatch_pending only takes pending rows.
    def claim_ids(limit:, now:)
      TriggerEvent.transaction do
        ids = TriggerEvent
          .stuck_for_relay(now)
          .limit(limit)
          .lock("FOR UPDATE SKIP LOCKED")
          .pluck(:id)
        if ids.any?
          TriggerEvent.where(id: ids).update_all(relay_state: "pending", relay_claimed_at: now, updated_at: now)
        end
        ids
      end
    end
  end
end
