# frozen_string_literal: true

class SessionAdmissionService
  class Stopped < StandardError; end

  # A permit that does not match the reservation it names. Deliberately a
  # subclass, so every existing `rescue Stopped` keeps treating it the same way —
  # what it buys is the ability to tell it apart from the three benign reasons a
  # permit is closed. Somebody closing a dialog or cancelling a run is expected
  # control flow; a token that no longer matches means something else restarted
  # this launch, which is a fault and must keep its report.
  class StalePermit < Stopped; end
  class UncertainOperation < StandardError; end

  # How many pools one drain pass may examine. Project/user mode creates one pool
  # per project and per user, so an unbounded scan would row-lock the whole
  # installation on every enqueue.
  POOL_SCAN_LIMIT = 200

  # A session outside a project is an agent login: interactive, short, and
  # launched by a person watching a dialog. It queues per user so that two
  # logins (say Claude and Codex) start at once while a runaway loop cannot
  # fill the cluster, and it draws on no company's budget.
  AUTH_POOL_LIMIT = 2

  class << self
    # The WRITER lock (AD-3). Serializes the small admission decisions — grant,
    # cancel, release, policy and pool-limit changes — so occupancy can never be
    # read stale between the count and the grant.
    #
    # Nothing slow belongs inside it: no runtime calls, no Temporal RPCs, and no
    # record save that touches half a dozen join tables.
    def transaction(&block)
      SessionAdmissionPolicy.current
      SessionAdmissionPolicy.transaction do
        policy = SessionAdmissionPolicy.lock.find(1)
        yield policy
      end
    end

    def enqueue!(session)
      # Read from the session's run and board before the lock (SessionAdmissionKey).
      place = SessionAdmissionKey.for(session)
      transaction do |policy|
        next session.session_admission if session.session_admission

        ensure_run_active!(session)
        key, limit = pool_configuration(policy, session)
        pool = SessionAdmissionPool.create_or_find_by!(key: key) do |p|
          p.limit = limit
          p.policy_revision = policy.revision
        end
        pool.lock!
        Sessions::Lifecycle.transition!(session, :enqueue)
        SessionAdmission.create!(terminal_session: session, session_admission_pool: pool, **place)
      end
    end

    # Puts a waiting session first in its project's queue, above the project's
    # order; the latest move goes first. Other projects are not passed. False
    # once it has a worker or has left the queue.
    def move_to_top!(admission)
      transaction do
        admission.lock!
        next false unless admission.admitted_at.nil? && admission.released_at.nil? && admission.stop_requested_at.nil?

        admission.update!(SessionAdmissionKey.move_to_top_key)
      end
    end

    # Grants across every pool at once, in the order SessionAdmissionOrder
    # picks. Pools of one company draw on one budget, so draining them pool by
    # pool would give a worker the company frees to whichever pool comes first
    # rather than to the one whose turn it is.
    def drain!(limit: 100)
      granted = []
      transaction do |policy|
        # Materialised first so the budget resolves every pool's company in one
        # query instead of one per pool.
        pools = pools_with_waiting_head.to_a.index_by(&:id)
        budget = SessionAdmissionBudget.new(pools.values.map(&:key))
        room = pools.transform_values { |pool| open_slots!(policy, pool) }
        order = SessionAdmissionOrder.new(pools: pools.values, queues: queue_heads(room, limit), room: room,
                                          budget: budget, refill: ->(pool, count) { queue_heads({ pool.id => count }, count)[pool.id] })

        while granted.size < limit && (admission = order.next_admission)
          begin
            ensure_run_active!(admission.terminal_session)
          rescue Stopped
            close_queued!(admission)
            order.dropped!(admission)
            next
          end
          admission.update!(admitted_at: Time.current, permit_token: SecureRandom.uuid, wait_reason: "dispatch_pending")
          granted << admission.id
          order.granted!(admission)
        end
      end
      granted
    end

    # `outcome` is the verdict written on a session that has not ended yet:
    # "cancelled" for a stop a person or the run asked for, "failed" for a
    # watchdog's. A session that already ended keeps its own: cancelling a run
    # does not relabel its finished steps.
    def cancel!(session, outcome: "cancelled")
      transaction do
        admission = session.session_admission&.lock!
        next unless admission
        admission.update!(stop_requested_at: admission.stop_requested_at || Time.current)
        verdict = session.reload.ended? ? nil : outcome
        if admission.unlaunched?
          close_queued!(admission, verdict)
        elsif verdict
          end_session!(session, verdict)
        end
      end
      session.reload
    end

    # cancel!(session, outcome: "failed") as a compare-and-set: nothing is stopped or
    # failed unless the block holds for the session's row, read under its lock inside the
    # writer lock. The error message is written in the same transaction, so a session
    # that is not failed does not get one either (Sessions::Lifecycle.fail_if).
    # @return [Boolean] whether the session was failed
    def fail_if!(session, error_message: nil)
      failed = transaction do
        admission = session.session_admission&.lock!
        next false unless admission

        session.lock!
        next false if session.ended? || !yield(session)

        admission.update!(stop_requested_at: admission.stop_requested_at || Time.current)
        session.update!(error_message: error_message) if error_message.present?
        if admission.unlaunched?
          close_queued!(admission, "failed")
        else
          end_session!(session, "failed")
        end
        true
      end
      session.reload
      failed
    end

    # Read-only permit check. Deliberately takes no lock: it is called on every
    # container phase, and a stop marker that lands a millisecond later is
    # caught by #begin_operation!, which does lock.
    def permit!(admission_id, token)
      admission = SessionAdmission.find(admission_id)
      # Split by reason rather than raising one error for four conditions: three
      # of these are somebody stopping their own work, and one is an anomaly.
      # Reporting them together meant either losing the anomaly in the noise or
      # paging on ordinary cancellations.
      raise StalePermit, "Session admission permit is stale" if admission.permit_token != token
      if admission.released_at || admission.stop_requested_at || admission.admitted_at.nil?
        raise Stopped, "Session admission is closed"
      end
      ensure_run_active!(admission.terminal_session)
      admission
    end

    # The fencing point for anything that may reach the runtime. Locks the
    # admission — not the installation-wide policy row — because the operation
    # ledger is per-admission and this runs on every create/start/exec phase.
    def begin_operation!(admission_id, token, phase)
      SessionAdmission.transaction do
        admission = SessionAdmission.lock.find(admission_id)
        permit!(admission.id, token)
        operation = admission.session_runtime_operations.find_by(phase: phase)
        if operation
          return operation if operation.state == "completed"
          unless operation.state == "retryable" || operation.replayable?
            # Only the phases that cannot be repeated get here now, so the message
            # can stop guessing: `exec` holds no reservation (MATERIALIZING_PHASES
            # excludes it), and saying otherwise sent operators after a leak that
            # does not exist.
            raise UncertainOperation,
              "Unresolved #{phase}: an earlier attempt never reported back (it timed out or its worker " \
              "was lost), and repeating it could run it twice; #{operation.reservation_note}"
          end
          operation.update!(state: "in_flight", error: nil)
        else
          operation = admission.session_runtime_operations.create!(phase: phase)
        end
        operation
      end
    end

    def release!(admission)
      transaction do
        admission.reload.lock!
        next if admission.released_at
        # Only an operation that can still put a workload on the cluster keeps
        # the slot (SessionRuntimeOperation::MATERIALIZING_PHASES). Callers
        # release after confirming absence, which is what makes an unresolved
        # `exec` harmless: it has nothing left to run inside.
        raise UncertainOperation, "Runtime operation unresolved" if admission.session_runtime_operations.pinning.exists?
        admission.stop_waiting
        admission.update!(released_at: Time.current, launch_state: "closed")
      end
    end

    def ensure_run_active!(session)
      run = session.step_run&.workflow_run
      raise Stopped, "Workflow cancelled" if run && (run.stop_requested? || run.ended?)
    end

    private

    # How many more sessions the pool's own cap lets in. Locks the pool, and
    # refreshes its cap from the policy, before any of its admissions is touched.
    def open_slots!(policy, pool)
      pool.lock!
      head = waiting.where(session_admission_pool_id: pool.id).order(:id).first
      return 0 unless head

      key, cap = pool_configuration(policy, head.terminal_session)
      # A head whose scope no longer maps to this pool is an installation pool
      # left over from when the installation limit selected which pool a
      # session belonged to. Nothing is ever added to one again, so it is
      # drained against the cap it was created with rather than re-scoped.
      if key == pool.key
        pool.update!(limit: cap, policy_revision: policy.revision)
      else
        cap = pool.limit
      end
      [ cap - pool.session_admissions.occupied.count, 0 ].max
    end

    # For every pool that has room, in one query: its first waiting admissions in
    # the project's order, and its oldest ones, as many as its room or the
    # pass's limit lets in. The oldest decide which project is overdue and
    # which has waited longest (SessionAdmissionOrder). A long queue behind a
    # full pool is never read.
    def queue_heads(room, limit)
      open = room.select { |_, slots| slots.positive? }
      return {} if open.empty?

      partition = "PARTITION BY session_admissions.session_admission_pool_id"
      ranked = waiting.where(session_admission_pool_id: open.keys).select(
        "session_admissions.*",
        "ROW_NUMBER() OVER (#{partition} ORDER BY queue_class, order_bucket, order_key, session_admissions.id) AS order_rank",
        "ROW_NUMBER() OVER (#{partition} ORDER BY session_admissions.id) AS age_rank"
      )
      most = [ open.values.max, limit ].min
      SessionAdmission.from(ranked, :session_admissions)
                      .where("order_rank <= :most OR age_rank <= :most + 1", most: most).to_a
                      .group_by(&:session_admission_pool_id)
                      .to_h do |pool_id, rows|
                        count = [ open[pool_id], limit ].min
                        [ pool_id, rows.select { |row| row[:order_rank] <= count || row[:age_rank] <= count + 1 } ]
                      end
    end

    def waiting = SessionAdmission.queued

    # Only pools that actually have someone waiting are worth locking, and only
    # a bounded page of them per pass — the minutely reconciler picks up the
    # rest.
    def pools_with_waiting_head
      SessionAdmissionPool
        .where(id: waiting.select(:session_admission_pool_id))
        .order(:id)
        .limit(POOL_SCAN_LIMIT)
    end

    def close_queued!(admission, verdict = "cancelled")
      admission.stop_waiting
      admission.update!(released_at: Time.current, launch_state: "closed")
      end_session!(admission.terminal_session, verdict) if verdict
    end

    # Through Sessions::Lifecycle, so the ending is recorded like any other. A
    # failure's wake-up of the parent run waits for the commit (on_failed).
    def end_session!(session, verdict)
      Sessions::Lifecycle.transition!(session, verdict == "failed" ? :fail : :cancel)
    end

    # Every admitted session belongs to exactly one pool: its project's, or for an
    # agent login its user's. The company limit is a ceiling over the project
    # pools, spent in #drain!.
    def pool_configuration(_policy, session)
      return [ "user:#{session.user_id}", AUTH_POOL_LIMIT ] if session.project_id.blank?

      cap = SessionAdmissionPolicy.project_cap(session.project_id, session.company_id)
      [ "project:#{session.project_id}", cap || SessionAdmissionPool::UNBOUNDED_LIMIT ]
    end
  end
end
