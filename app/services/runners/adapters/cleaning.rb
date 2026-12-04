# frozen_string_literal: true

module Runners
  module Adapters
    # What cleans an environment after a session, shared by the types whose environment
    # outlives its session (`manual`, and `coder` under `reuse` and `reset`:
    # docs/design/agent-runtimes/runner-coder.md §18.3). It sends the two runner ops of
    # DESIGN.md §7.2 and reads their answers; what a failure means is the including
    # adapter's: `manual` takes the machine out of rotation, `coder` retires the
    # environment and its workspace.
    #
    # The including adapter supplies `fail!(environment, reason, holder:)` and
    # `cleanup_waits_for_unheard?(environment)`.
    #
    # Under `reuse`, `env.scrub`: the environment's containers and the session's outputs
    # go, the checkouts, caches and images stay. Under `reset`, or after a failed session
    # under either policy, `env.reset`: the workspace and cache volumes go too. A failed
    # scrub is followed by a reset.
    module Cleaning
      # Cleans the environment the session holds, with its ops. Answers:
      #
      # - `:cleaned`: the caller gives the environment back;
      # - `{ failed: message }`: the reset failed, a machine that does not answer
      #   included; the message names the environment and the reason;
      # - `:deferred`: only for a type whose cleanup waits for an unheard machine
      #   (`cleanup_waits_for_unheard?`): the session's reset expired while the machine
      #   was not heard, so the session keeps the machine and the cleanup sends a new
      #   reset when the machine is heard again. A machine heard throughout the reset's
      #   deadline that still did not answer is failed, so a runner that heartbeats but
      #   never runs ops does not hold its slot and get reset without end.
      #
      # `policy` is the runner's `reuse_policy` when the release reads it.
      def clean!(environment, session, context, policy: session.runner.reuse_policy)
        if !context.failed && Runner.reuse_policy?(policy)
          scrub = lifecycle_op(environment, session, context, "env.scrub", { "image" => context.scrub_image })
          return :cleaned if scrub.ok?

          Rails.logger.warn("[#{self.class.name}] session #{session.id}: #{scrub.message}; environment #{environment.key} is reset instead")
        end

        reset = lifecycle_op(environment, session, context, "env.reset", {})
        return :cleaned if reset.ok?

        if cleanup_waits_for_unheard?(environment) && reset.expired? && session.contact_lost? &&
           !RunnerEnvironment.find(environment.id).heard?
          Rails.logger.warn("[#{self.class.name}] session #{session.id}: #{reset.message}; environment #{environment.key} " \
                            "is not heard, so its reset is sent again when it is heard")
          return :deferred
        end

        Rails.logger.warn("[#{self.class.name}] session #{session.id}: #{reset.message}; environment #{environment.key} fails")
        reason = reset.expired? ? "the runner did not answer" : Infrastructure::Operations::Outcome.failure_text(reset.result)
        { failed: "#{environment.label} failed to reset after session #{session.id}: #{reason}" }
      end

      # The environments held by a session whose cleanup will never run, settled by
      # Core::Allocation.sweep_abandoned!: one environment of a stale session, under its
      # row lock, which an enqueue takes too, so two runs never send two resets. The
      # latest `env.reset` sent for that session says what is next:
      #
      # - none: a reset is sent as the session if the environment is heard now
      #   (`:reset_sent`), else nothing, and the next run looks again;
      # - still open: nothing;
      # - completed: the environment is free (`:released`);
      # - answered with an error: `fail!`, with that error;
      # - expired: `fail!`, "the runner did not answer", whether or not the runner took
      #   the reset and whether or not the environment was heard at the deadline. The
      #   sweep sends a reset only to an environment it hears, so carrying it out is the
      #   environment's own job; a runner stuck in an earlier op heartbeats but never
      #   polls ops, and would otherwise be sent a new reset every `lifecycle_op_timeout`
      #   for ever.
      #
      # Answers `:reset_sent`, `:released`, `:failed`, or `:untouched`: the environment no
      # longer qualifies (a Revoke let it go, or its session's cleanup is alive after
      # all), or nothing is to be done now. The reset's wake follows the transaction that
      # created it.
      def settle_abandoned_by_reset!(environment_id)
        Infrastructure::Store::Transactions.none_open!("#{self.class.name}#settle_abandoned!")
        sent = nil
        outcome = RunnerEnvironment.transaction do
          lock_runner_for_settlement(environment_id)
          environment = RunnerEnvironment.held_by_abandoned_session.lock.find_by(id: environment_id)
          next :untouched if environment.nil?

          session = environment.current_session
          operation = RunnerOperation.latest_reset(environment, session)
          next :untouched if operation&.deliverable?

          result, sent = settle_by(environment, session, operation)
          result
        end
        Infrastructure::Operations::Queue.wake(sent) if sent
        outcome
      end

      private

      # Taken before the environment's row lock in a settlement, for a type whose freeing
      # reads something the environment's runner owns. The runner's lock comes first in
      # every lock order (Locks). `manual` takes nothing.
      def lock_runner_for_settlement(_environment_id) = nil

      # Gives back an environment whose reset completed. The including adapter may decide
      # otherwise under the locks the settlement holds; `manual` always frees it.
      def free_cleaned!(environment, session)
        Infrastructure::Store::Environments.free!(environment, session)
      end

      # One op of the session's cleanup on the environment it holds, with its own
      # lifecycle deadline.
      def lifecycle_op(environment, session, context, op, payload)
        Infrastructure::Operations::Run.call(environment, session, op: op, payload: payload,
                                                                   deadline_at: context.deadline_at.call, on_wait: context.on_wait)
      end

      # Answers the outcome and the op created, when one was: its wake follows the
      # caller's transaction.
      def settle_by(environment, session, operation)
        if operation&.completed?
          free_cleaned!(environment, session)
          [ :released, nil ]
        elsif operation&.failed?
          fail!(environment, "#{environment.label} failed to reset after stale session #{session.id}: " \
                             "#{Infrastructure::Operations::Outcome.failure_text(operation.result)}", holder: session)
          [ :failed, nil ]
        elsif operation&.expired?
          fail!(environment, "#{environment.label} failed to reset after stale session #{session.id}: " \
                             "the runner did not answer", holder: session)
          [ :failed, nil ]
        elsif environment.heard?
          deadline = Settings.runners.lifecycle_op_timeout.to_f.seconds.from_now
          sent = Infrastructure::Operations::Queue.enqueue!(environment, op: "env.reset", payload: {}, deadline_at: deadline, session: session)
          [ :reset_sent, sent ]
        else
          [ :untouched, nil ]
        end
      end
    end
  end
end
