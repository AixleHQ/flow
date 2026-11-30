# frozen_string_literal: true

module Runners
  module Core
    # Which environment of a runner a session holds, for every runner type
    # (docs/design/agent-runtimes/runner-layers.md §3, runner-coder.md §5): taking a
    # free one or making a new one, setting and clearing the hold, the lock order and
    # the `max_environments` count. What differs between types is a method of
    # Runners::Adapter, called from here: this module reads no runner type, no
    # capability and no policy. It owns the transaction, the order of locks, and the
    # IO step after the commit (the adapter's teardown, the relay's signal).
    #
    #   environment = Runners::Core::Allocation.acquire!(session)                    # held and ready, or raises
    #   Runners::Core::Allocation.release!(environment, session, context)            # the session is done with it
    #   Runners::Core::Allocation.cleanup_ready?(session, environment)               # RunnerRuntime#cleanup_ready?
    #   Runners::Core::Allocation.stop_first?(environment)                           # whether the cleanup sends `container.stop`
    #   Runners::Core::Allocation.sweep_abandoned!                                   # environments of sessions whose cleanup will never run
    #   Runners::Core::Allocation.scan_contact!(session, environment)                # the dead-container scan's contact check
    #
    # An environment is held through runner_environments.current_session_id, set
    # under the environment's row lock, with a unique index, so two sessions never
    # take one environment; the session records the environment it ran on in
    # terminal_sessions.runner_environment_id. Operations::Queue.enqueue! checks the
    # hold under the same lock, so a session's op is created only while it holds the
    # environment. An environment that is not heard within 90 s
    # (RunnerEnvironment.heard) is offline and is given no session.
    #
    # An environment fails (`failed`) only for a failure of its own or of its runner:
    # a reset that failed, a check-in that reports missing prerequisites, a refresh
    # token presented twice, a build that did not finish. A session's outcome never
    # fails an environment, and nothing here keeps a failure count.
    #
    # The locks are taken in one order, every issuer and revoker's
    # (Infrastructure::Store::Locks): the runner (`FOR UPDATE` here, for every type,
    # so the count of `acquire!`'s step 2 is serial), then the environment, then its
    # credentials.
    module Allocation
      CONTACT_LOST_MESSAGE = "Runner environment lost contact for 15 minutes."

      module_function

      # The environment the session holds, or a free one it takes now, or one it makes
      # (§5.1). Raises ContainerRuntime::CapacityError, which the admitted container
      # workflow answers by waiting (`capacity_wait`), when nothing is free and nothing
      # can be made, and Errors::Pending until the environment is ready;
      # Errors::NoEnvironment when the runner has nothing that can take a session. Two
      # attempts for one session (a retried create) get the same environment: the one
      # that loses the race on the hold's unique index answers the winner's. The
      # adapter advances the environment once after the lock is released (its IO is
      # outside the runner lock).
      def acquire!(session)
        Infrastructure::Store::Transactions.none_open!("Core::Allocation.acquire!")
        environment, taken = existing(session) || take_or_find!(session)
        Infrastructure::Relay::Signals.machine_session(environment.id, session.id) if taken
        ready!(environment)
        environment
      end

      # The session is done with the environment (after its container was stopped):
      # its adapter cleans it and gives it back, or begins deleting it. The session's
      # outcome is not counted. When the state change left the environment
      # `tearing_down`, its teardown follows, then the relay is told if the hold went.
      def release!(environment, session, context)
        Infrastructure::Store::Transactions.none_open!("Core::Allocation.release!")
        adapter = Adapter.for(environment.runner)
        before = Infrastructure::Store::Environments.holder_id(environment)
        adapter.release!(environment, session, context)
        finish_leaving!(adapter, environment, before)
      end

      # Whether the session's cleanup can run now: false while any op is still
      # `pending` or `delivered` on the environment the session holds, an `env.reset`,
      # which names no session, included: the session holds it, so every op on it is
      # the session's. The runner runs an environment's ops one at a time, in order, so
      # a cleanup op would wait behind it and expire. A session failed because its
      # machine stopped answering keeps it, and so its slot, until it is heard again:
      # its ops would only expire. Whether the cleanup waits for an environment that
      # is not heard is the type's answer.
      def cleanup_ready?(session, environment)
        return true if environment.nil?
        return false if session.contact_lost? && !environment.heard? && Adapter.for(environment.runner).cleanup_waits_for_unheard?(environment)

        !RunnerOperation.deliverable.exists?(runner_environment_id: environment.id)
      end

      # Whether the cleanup sends `container.stop` first: the environment is heard, or
      # its type waits for it to be heard again. The stop of an environment that is not
      # heard and not waited for would only expire.
      def stop_first?(environment)
        environment.heard? || Adapter.for(environment.runner).cleanup_waits_for_unheard?(environment)
      end

      # The environments held by a session whose cleanup will never run (a stale
      # session: its workflow ended without one, so nothing cleans its environment),
      # settled one by one by their adapter (`Adapter#settle_abandoned!`), by the
      # schedule every minute (Workflows::RunnerAbandonedMachinesSweepWorkflow). It
      # never waits for an op: it creates op rows and reads their outcomes, so a
      # silent machine holds up nothing. An error on one environment is logged and
      # does not stop the others; the next run tries again.
      #
      # Answers how many environments were looked at, how many a reset was sent to,
      # how many were freed or failed, and how many raised.
      def sweep_abandoned!
        Infrastructure::Store::Transactions.none_open!("Core::Allocation.sweep_abandoned!")
        counts = { checked: 0, reset_sent: 0, released: 0, failed: 0, errors: 0 }
        RunnerEnvironment.held_by_abandoned_session.includes(:runner).find_each do |environment|
          counts[:checked] += 1
          adapter = Adapter.for(environment.runner)
          before = environment.current_session_id
          outcome = adapter.settle_abandoned!(environment.id)
          counts[outcome] += 1 if counts.key?(outcome)
          finish_leaving!(adapter, environment, before)
        rescue StandardError => e
          counts[:errors] += 1
          Rails.logger.error("[Runners::Core::Allocation] abandoned environment #{environment.id}: #{e.class}: #{e.message}")
          Sentry.capture_exception(e, extra: { runner_environment_id: environment.id })
        end
        counts
      end

      # A runner session whose environment is not heard (docs/design/agent-runtimes/DESIGN.md
      # §6.7), for the dead-container scan: `:heard` when the environment's adapter can
      # see the session's container, so the scan asks the runtime; `:waiting` when the
      # environment is not heard and has not been for the grace yet; `:failed` when it
      # has not been heard for GRACE and the session was failed, unless it was already
      # finishing.
      #
      # The session keeps its environment, and so its admission slot, while the
      # environment is away: it is marked (TerminalSession#contact_lost?), and its
      # cleanup waits (`cleanup_ready?`) until the environment is heard again, then
      # stops the container, resets the environment and releases the slot. A runner that
      # is revoked or deleted never hears its environments again, so its session lets
      # the environment go when it fails, and the cleanup releases the slot at once.
      def scan_contact!(session, environment, now: Time.current)
        return :heard unless Adapter.for(session.runner).observe(environment, now: now) == :unknown
        return :waiting unless Infrastructure::Gateway::Liveness.lapsed?(environment, now: now)

        session.mark_contact_lost!(now)
        # A compare-and-set: a session that finished or was cancelled meanwhile keeps its outcome.
        failed = Sessions::Lifecycle.fail_if(session, expected_state: session.state, error_message: CONTACT_LOST_MESSAGE)
        unless failed
          session.clear_contact_lost!
          return :waiting
        end

        if session.runner.retired?
          let_go_id = Infrastructure::Store::Environments.let_go!(session)
          Infrastructure::Relay::Signals.machine_session(let_go_id, nil) if let_go_id
        end
        :failed
      end

      # -- The start path's steps ---------------------------------------------------

      # The session's own environment, when it holds one already: a retried acquire.
      def existing(session)
        environment = Infrastructure::Store::Environments.held_by(session)
        [ environment, false ] if environment
      end
      private_class_method :existing

      def take_or_find!(session)
        [ take!(session), true ]
      rescue ActiveRecord::RecordNotUnique
        environment = Infrastructure::Store::Environments.held_by(session) || raise
        [ environment, false ]
      end
      private_class_method :take_or_find!

      # The adapter's step, once, outside the runner lock: `:ready`, or Pending.
      def ready!(environment)
        adapter = Adapter.for(environment.runner)
        return if adapter.advance!(environment) == :ready

        environment.reload
        raise Errors::Pending, "Starting an environment on runner \"#{environment.runner.name}\" (#{environment.state.to_s.humanize(capitalize: false)})."
      end
      private_class_method :ready!

      # The runner is locked first, in the one order every issuer and revoker uses
      # (runner, then environment): a Revoke either waits for this acquisition and
      # finds the hold it made, or commits first and the acquisition refuses a revoked
      # or deleted runner with the launch check's message (§9.3).
      #
      # 1. An idle, heard environment of the runner, lowest id first, taken
      #    `FOR UPDATE SKIP LOCKED`.
      # 2. Else, when the adapter makes a new environment and the runner's
      #    environments that are not `gone` number fewer than `max_environments` (null
      #    means `max_concurrency`), the row the adapter described, held by the session.
      #    `tearing_down` and `failed` rows count until they are `gone`, so a slow
      #    delete cannot let the pool grow past its limit.
      # 3. Else the adapter's wait (`manual`: its machines are busy or offline).
      def take!(session)
        # A savepoint of its own, so a lost race on the hold's unique index
        # leaves a caller's transaction usable for #take_or_find!'s second look.
        RunnerEnvironment.transaction(requires_new: true) do
          runner = Infrastructure::Store::Locks.runner_for_update!(session.runner_id)
          refuse_retired!(runner, session)
          adapter = Adapter.for(runner)

          # Idempotent for a session (§5.1): a concurrent attempt of this session
          # may have taken its environment while this one waited for the lock.
          held = Infrastructure::Store::Environments.held_by(session)
          next held if held

          environment = Infrastructure::Store::Environments.take_free!(runner, session) || make!(runner, adapter, session)
          # A fresh instance, so the caller's session object, a strategy's with
          # changes of its own, is neither saved nor changed here.
          TerminalSession.find(session.id).update!(runner_environment: environment)
          environment
        end
      end
      private_class_method :take!

      def make!(runner, adapter, session)
        attributes = adapter.new_environment(runner)
        adapter.wait_for_environment!(runner, session) if attributes.nil?

        limit = runner.max_environments || runner.max_concurrency
        in_use = RunnerEnvironment.where(runner_id: runner.id).not_gone.count
        if in_use >= limit
          raise ContainerRuntime::CapacityError.new(
            "Waiting for an environment of runner \"#{runner.name}\": it is at its limit of #{limit} " \
            "#{limit == 1 ? 'environment' : 'environments'}.", reason: Reasons::CAPACITY
          )
        end

        Infrastructure::Store::Environments.create!(runner: runner, attributes: attributes, holder: session)
      end
      private_class_method :make!

      def refuse_retired!(runner, session)
        return unless runner.retired?

        pick_from = session.workflow_step? ? "on the workflow" : "for the session"
        Infrastructure::Store::RunnerStatus.check!(runner, pick_from)
      rescue Errors::Refused => e
        raise Errors::NoEnvironment, e.message
      end
      private_class_method :refuse_retired!

      # What follows a state change that may have taken the environment out of
      # service: the teardown of one that is `tearing_down` (its IO, idempotent), then
      # the relay is told if the hold went. Runs after the adapter's own transactions.
      def finish_leaving!(adapter, environment, held_before)
        adapter.teardown!(environment) if RunnerEnvironment.tearing_down.exists?(environment.id)
        Infrastructure::Relay::Signals.hold_changed(environment.id, held_before)
      end
      private_class_method :finish_leaving!
    end
  end
end
