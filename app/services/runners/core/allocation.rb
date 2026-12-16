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
    #   Runners::Core::Allocation.scan_contact!(session)                              # the dead-container scan's contact check
    #   Runners::Core::Allocation.reconcile!                                          # the minutely pass over the environments the platform made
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
      # A `gone` environment is looked at for a hold left on its machine (a workspace locked
      # by an allocate that was still in flight when it ended) for this long. The sweep is
      # bounded by this one day and is not ordered: a hold whose delete Coder refuses for
      # longer than a day is no longer swept (runner-coder.md §17).
      SWEEP_WINDOW = 1.day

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
        adapter.finish_leaving!(environment, before)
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
          adapter.finish_leaving!(environment, before)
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
      def scan_contact!(session, now: Time.current)
        environment = session.runner_environment
        adapter = Adapter.for(session.runner)
        return :heard unless adapter.observe(environment, now: now) == :unknown
        return :waiting unless Infrastructure::Gateway::Liveness.lapsed?(environment, now: now)

        session.mark_contact_lost!(now)
        # A compare-and-set: a session that finished or was cancelled meanwhile keeps its outcome.
        failed = Sessions::Lifecycle.fail_if(session, expected_state: session.state, error_message: CONTACT_LOST_MESSAGE)
        unless failed
          session.clear_contact_lost!
          return :waiting
        end

        adapter.let_go!(session) if session.runner.retired?
        :failed
      end

      # The minutely pass over the environments the platform made (runner-coder.md §11),
      # which no session advances any more. Each step is idempotent, and one that raises is
      # logged and does not stop the others:
      #
      # 0. an idle environment that no session holds and that is not heard
      #    (`RunnerEnvironment#heard?`, `ONLINE_WINDOW`) is retired: `failed`, then
      #    `tearing_down` (`Adapter#retire_unheard!`), runner-coder.md §18.6. A warm workspace
      #    that Coder stopped or deleted is found by its silence, so it does not hold
      #    `max_environments` for ever. A busy environment is the session's, and contact
      #    loss owns it;
      # 1. an environment past its build timeout whose session no longer retries fails
      #    (`Adapter#advance!` applies the timeout rule);
      # 2. a `failed` one begins its teardown (`Adapter#fail!`);
      # 3. a `tearing_down` one is deleted again (`Adapter#teardown!`, which ends it when the
      #    machine is gone);
      # 4. a `gone` one is asked once more, for a hold left on its machine, which the adapter
      #    deletes before it lets the hold go (not one whose runner has no integration left).
      #
      # 5. a held idle environment of a runner with an integration gets its machine's
      #    autostop deadline moved forward (`Adapter#keep_alive!`, runner-coder.md §19). It runs
      #    last, so a slow Coder cannot delay the teardown retries, and an integration that does
      #    not answer is asked once for the pass.
      #
      # Steps 3 and 4 start or retry at most `Settings.runners.max_teardowns_per_run`
      # deletions, shared. The teardown a session's own cleanup starts is not counted, and
      # an answer of `:gone` for a `gone` one (nothing held) costs nothing.
      #
      # Answers how many of each were done.
      def reconcile!(now: Time.current)
        Infrastructure::Store::Transactions.none_open!("Core::Allocation.reconcile!")
        counts = { retired: 0, timed_out: 0, failed: 0, retried: 0, swept: 0, errors: 0,
                   extended: 0, deadline_refused: 0, deadline_unreachable: 0 }
        budget = Settings.runners.max_teardowns_per_run.to_i

        silent = RunnerEnvironment.platform_made.idle_unheld.not_heard_since(now - RunnerEnvironment::ONLINE_WINDOW)
        each_reconciled(silent, counts) do |environment, adapter|
          counts[:retired] += 1 if adapter.retire_unheard!(environment, now: now)
        end
        each_reconciled(RunnerEnvironment.platform_made.build_overdue(now).without_live_holder, counts) do |environment, adapter|
          adapter.advance!(environment, now: now)
        rescue Errors::ProvisionError
          counts[:timed_out] += 1
        end
        each_reconciled(RunnerEnvironment.platform_made.failed, counts) do |environment, adapter|
          adapter.fail!(environment, environment.state_reason)
          counts[:failed] += 1
        end
        each_reconciled(RunnerEnvironment.platform_made.tearing_down.order(:updated_at, :id), counts, until_spent: -> { budget <= 0 }) do |environment, adapter|
          budget -= 1
          # The one attempted longest ago goes first, so a delete Coder keeps refusing cannot starve the others.
          environment.touch
          adapter.teardown!(environment)
          counts[:retried] += 1
        end
        # A runner whose integration was removed has no hold the adapter could delete: skip it.
        swept = RunnerEnvironment.platform_made.gone.where(RunnerEnvironment.arel_table[:updated_at].gteq(now - SWEEP_WINDOW))
                                 .where(runner_id: Runner.where.not(integration_id: nil).select(:id))
        each_reconciled(swept, counts, until_spent: -> { budget <= 0 }) do |environment, adapter|
          next if adapter.teardown!(environment) == :gone

          budget -= 1
          counts[:swept] += 1
        end
        keep_held_alive!(now, counts)
        counts
      end

      def keep_held_alive!(now, counts)
        held = RunnerEnvironment.platform_made.where(state: "idle").holding_session
                                .where(runner_id: Runner.where.not(integration_id: nil).select(:id))
        unreachable = Set.new
        each_reconciled(held, counts) do |environment, adapter|
          next if unreachable.include?(environment.runner.integration_id)

          case adapter.keep_alive!(environment, now: now)
          when :extended then counts[:extended] += 1
          when :refused then counts[:deadline_refused] += 1
          when :unreachable
            counts[:deadline_unreachable] += 1
            unreachable << environment.runner.integration_id
          end
        end
      end
      private_class_method :keep_held_alive!

      def each_reconciled(scope, counts, until_spent: -> { false })
        scope.includes(:runner).to_a.each do |environment|
          break if until_spent.call

          yield environment, Adapter.for(environment.runner)
        rescue StandardError => e
          counts[:errors] += 1
          Rails.logger.error("[Runners::Core::Allocation] reconcile of environment #{environment.id}: #{e.class}: #{e.message}")
          Sentry.capture_exception(e, extra: { runner_environment_id: environment.id })
        end
      end
      private_class_method :each_reconciled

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
        RunnerEnvironment.transaction do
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

        limit = runner.environment_limit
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
    end
  end
end
