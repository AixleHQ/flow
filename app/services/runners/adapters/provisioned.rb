# frozen_string_literal: true

module Runners
  module Adapters
    # The abstract base of the types whose environments the platform makes
    # (docs/design/agent-runtimes/runner-layers.md §5.5, runner-coder.md §5.2). Its
    # `advance!` is the step machine toward an environment being ready; the subclass
    # supplies the three things that differ, and the rest of the interface:
    #
    #   provision(environment)         # no machine yet: ask for one. :pending or :ready
    #   prepare(environment)           # a machine is named: ask again. :pending or :ready
    #   inject_bootstrap(environment)  # the machine is ready: install `aixle-runner` on it
    #   teardown!(environment)         # delete the machine; `finish_teardown` once it is gone
    #   new_environment, capabilities, check_health, observe, launch_refusal,
    #   issue_registration!, listed_environments, machine_counts
    #
    # `provision` writes the machine's name with `record_external_id!`, which sets
    # `boot_started_at` on the first write only.
    #
    # One step per call, decided by the state, and each step idempotent, because
    # Temporal retries the phase:
    #
    # - `provisioning`: past the timeout, the environment fails. With no
    #   `external_id`, `provision`; with one, `prepare`. `:pending` until the
    #   machine is ready. Then `inject_bootstrap` (once: an environment with a
    #   registration token minted already was installed on, or was being, and
    #   fails rather than install twice), then `finish_build` if the row is still
    #   `provisioning` (`register` may have moved it, runner-coder.md §8.4).
    # - `booting`: waits for the check-in; past the timeout, the environment fails.
    # - `idle`: ready.
    # - `failed`, `tearing_down` and `gone`: the session that holds it cannot get
    #   it, and fails with the reason.
    #
    # The calls of the subclass (HTTP, SSH) run with no lock of ours, and the result of
    # each is saved under the row's own lock. The step does not re-read the
    # environment after each call to see whether a teardown began meanwhile: a machine
    # given after the teardown finished is deleted by the reconciler's sweep (§11). A
    # ProvisionError from the subclass fails the environment with its message and
    # propagates; a CapacityError (the integration has nothing to give) leaves the row
    # `provisioning`, with no machine and no clock, and the retry asks again.
    #
    # This class never writes a session's state.
    class Provisioned < Adapter
      # -- The hooks of the subclass ------------------------------------------------

      def provision(_environment) = raise(NotImplementedError)
      def prepare(_environment) = raise(NotImplementedError)
      def inject_bootstrap(_environment) = raise(NotImplementedError)

      # -- Registration ---------------------------------------------------------

      # The platform installs the runner on the machines of this type: nobody mints
      # a token by hand.
      def issue_registration!(_runner, created_by: nil)
        raise Infrastructure::Credentials::Refused.new("runner_not_manual", "Only a manual runner registers machines.")
      end

      # The row a bound token registers into (runner-coder.md §8.4), locked under the
      # runner's lock and before the token's: one of the credential's runner, being
      # built (`provisioning` or `booting`), else the token is refused.
      def lock_registration_target!(credential)
        environment = RunnerEnvironment.where(id: credential.runner_environment_id, runner_id: credential.runner_id).lock.first
        unless environment&.being_built?
          raise Infrastructure::Credentials::Refused.new("invalid_token", "The registration token is used, revoked or expired.")
        end

        environment
      end

      # A machine registering into the locked row the platform made for it. It records
      # what the machine reports, and moves to `booting` when it was still
      # `provisioning` (the install call had not returned yet; the step that installs
      # re-reads the row and fires no second transition).
      def register_machine!(_credential, target, attributes)
        if attributes[:display_name].blank?
          raise Infrastructure::Credentials::Refused.new("invalid_registration", "Display name can't be blank")
        end

        environments.locked(target) do |row|
          unless row.update(attributes)
            raise Infrastructure::Credentials::Refused.new("invalid_registration", row.errors.full_messages.to_sentence)
          end

          row.may_finish_build? ? environments.apply!(row, :finish_build) : row
        end
      end

      # The first check-in of an environment the platform created (`booting`) moves
      # it to `idle`, once its preflight reported nothing wrong (runner-coder.md §8.4):
      # it is never `idle` before. A check-in that arrives twice is not an error.
      def check_in!(environment)
        environments.locked(environment) do |row|
          environments.apply!(row, :check_in) if row.may_check_in?
        end
      end

      # §6.1 for a provisioned environment: its credentials end, a live session fails
      # with the machine's message, and the teardown begins (`teardown!` follows, run
      # by the caller). Answers the id of the session the environment held.
      def end_registration!(environment, ended_by:)
        held = environments.locked_under_runner(environment) do |locked|
          held_session_id = locked.current_session_id
          environments.apply!(locked, :begin_teardown, reason: ended_by) if locked.may_begin_teardown?
          Infrastructure::Credentials::Revocation.revoke_environment!(locked)
          held_session_id
        end
        end_session(environment, held, ended_by) if held
        held
      end

      # -- The start path -----------------------------------------------------------

      # The default wait when none is free and none can be made: for a free environment.
      def wait_for_environment!(runner, _session)
        raise ContainerRuntime::CapacityError.new(
          "Waiting for a free environment on runner \"#{runner.name}\".", reason: Reasons::CAPACITY
        )
      end

      # Answers `:ready` or `:pending`, or raises Errors::ProvisionError.
      def advance!(environment, now: Time.current)
        Infrastructure::Store::Transactions.none_open!("#{self.class.name}#advance!")
        environment = RunnerEnvironment.find(environment.id)

        case environment.state.to_s
        when "provisioning" then provisioning_step!(environment, now)
        when "booting" then booting_step!(environment, now)
        when "idle" then :ready
        else raise Errors::ProvisionError, unusable_message(environment)
        end
      end

      # A provisioned environment is not reused: it begins its teardown, which the
      # caller then runs (`teardown!`). Does not count the session's outcome.
      def release!(environment, session, _context)
        Infrastructure::Store::Transactions.none_open!("#{self.class.name}#release!")
        environments.locked(environment, holder: session) do |locked|
          environments.apply!(locked, :begin_teardown) if locked.may_begin_teardown?
        end
      end

      # Out of rotation with the reason, and its teardown begins. With a `holder`,
      # only while that session still holds it. A row already `gone` stays gone.
      def fail!(environment, reason, holder: nil)
        environments.locked(environment, holder: holder) do |locked|
          environments.apply!(locked, :mark_failed, :begin_teardown, reason: reason) if locked.may_mark_failed?
        end
      end

      # An idle environment that no session holds and that is not heard (runner-coder.md
      # §18.6) is retired: out of rotation with the reason, and its teardown begins. Checked
      # again under the row's lock, so a session that took it or a heartbeat that arrived
      # meanwhile leaves it alone. Answers whether it was retired.
      def retire_unheard!(environment, now: Time.current)
        environments.locked(environment) do |locked|
          next false unless locked.idle? && locked.current_session_id.nil? && !locked.heard?(now)

          environments.apply!(locked, :mark_failed, :begin_teardown,
                              reason: "#{locked.key} was not heard for #{RunnerEnvironment::ONLINE_WINDOW.to_i} seconds while idle")
          true
        end || false
      end

      # A provisioned environment is not reset: the one held by a session whose
      # cleanup will never run begins its teardown. Answers `:released`, or
      # `:untouched` when it no longer qualifies.
      def settle_abandoned!(environment_id)
        Infrastructure::Store::Transactions.none_open!("#{self.class.name}#settle_abandoned!")
        environment = RunnerEnvironment.held_by_abandoned_session.find_by(id: environment_id)
        return :untouched if environment.nil?

        release!(environment, environment.current_session, nil)
        :released
      end

      # The environment is replaced: its teardown begins and the caller runs it.
      def rebuild!(environment)
        environments.locked(environment) do |locked|
          environments.apply!(locked, :begin_teardown) if locked.may_begin_teardown?
        end
      end

      # A machine the platform makes is heard again or is gone: the cleanup does not wait.
      def cleanup_waits_for_unheard?(_environment) = false

      # The machine's name, written under the row's lock. `boot_started_at` is set with
      # the first one and never changed by a later one.
      def record_external_id!(environment, external_id, now: Time.current)
        environments.locked(environment) do |locked|
          attributes = { external_id: external_id }
          attributes[:boot_started_at] = now if locked.external_id.blank? && locked.boot_started_at.nil?
          locked.update!(attributes)
        end
      end

      private

      def environments = Infrastructure::Store::Environments

      def provisioning_step!(environment, now)
        fail_environment!(environment, timed_out_message(environment)) if timed_out?(environment, now)

        result = with_failure(environment) do
          environment.external_id.blank? ? provision(environment) : prepare(environment)
        end
        return :pending unless result == :ready

        install!(environment)
        :pending
      end

      def install!(environment)
        fresh = RunnerEnvironment.find(environment.id)
        return unless fresh.provisioning?

        if fresh.credentials.where(kind: "registration").exists?
          fail_environment!(fresh, "The install on environment #{fresh.external_id} was interrupted.")
        end

        with_failure(fresh) { inject_bootstrap(fresh) }
        environments.locked(fresh) { |locked| environments.apply!(locked, :finish_build) if locked.provisioning? }
      end

      def booting_step!(environment, now)
        fail_environment!(environment, timed_out_message(environment)) if timed_out?(environment, now)

        :pending
      end

      # The environment fails with `message`, whatever the step that found it: `mark_failed`,
      # which clears the hold. The environment is then torn down (the session's cleanup or
      # the reconciler: §9.3, §11).
      def fail_environment!(environment, message)
        environments.locked(environment) do |locked|
          environments.apply!(locked, :mark_failed, reason: message) if locked.may_mark_failed?
        end
        raise Errors::ProvisionError, message
      end

      def with_failure(environment)
        yield
      rescue Errors::ProvisionError => e
        fail_environment!(environment, e.message)
      end

      def timed_out?(environment, now)
        environment.boot_started_at.present? && environment.boot_started_at + timeout <= now
      end

      def timeout = Settings.runners.bootstrap_timeout.to_f.seconds

      def timed_out_message(environment)
        minutes = (timeout / 60).round
        if environment.booting?
          "Environment started but aixle-runner did not check in within #{minutes} min. " \
            "Check that the environment can reach #{Settings.domain}:443."
        else
          "The environment was not ready within #{minutes} min."
        end
      end

      def unusable_message(environment)
        reason = environment.state_reason.presence
        "The environment #{environment.state.to_s.humanize(capitalize: false)}#{": #{reason}" if reason}"
      end
    end
  end
end
