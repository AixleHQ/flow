# frozen_string_literal: true

module Runners
  module Core
    # What a runner's pages and checks need that is not a session or a registration
    # (docs/design/agent-runtimes/runner-layers.md §3.1): the form, the save, the health
    # check and the list of a runner's environments. Each reads the type through its
    # adapter or through its data (Infrastructure::ConfigSchema), never by naming it.
    module Management
      module_function

      # -- The form ---------------------------------------------------------------------

      # The runner types the form offers, with each type's config schema and what it can do.
      def runner_types
        Adapter.available_types.map do |runner_type|
          adapter = Adapter.for_type(runner_type)
          {
            runner_type: runner_type,
            config_schema: DeepKeyCamelizer.verbatim(adapter.config_schema),
            capabilities: adapter.capabilities(Runner.new(runner_type: runner_type)).to_h,
            DeepKeyCamelizer::PRESERVE_MARKER => [ "configSchema" ]
          }
        end
      end

      # The attributes a person may set from the form (DESIGN.md §3.2): the type, and the
      # integration, only when the runner is created (`creating`).
      def form_attributes(params, creating:)
        runner = params.require(:runner)
        attributes = runner.permit(:name, :max_concurrency, :max_environments, :reuse_policy)
        if creating
          attributes[:runner_type] = runner[:runner_type]
          attributes[:integration_id] = runner[:integration_id] if runner.key?(:integration_id)
        end
        attributes[:config] = config(runner[:config]) if runner.key?(:config)
        attributes
      end

      def config(value)
        value.respond_to?(:to_unsafe_h) ? value.to_unsafe_h : value
      end
      private_class_method :config

      # Saves the runner with its type's capabilities. False, with the reasons on the
      # runner, for a type that is not available yet or a name already taken.
      def save(runner)
        raise Adapter::UnavailableType, "#{runner.runner_type} runners are not available yet" if runner.new_record? && !Adapter.available?(runner.runner_type)

        return false if execution_mode_locked?(runner)

        capabilities = Adapter.for(runner).capabilities(runner)
        runner.capabilities = capabilities.to_h
        created = runner.new_record?
        return false unless save_with_idle_environments(runner)

        check_created!(runner) if created && capabilities.provisionable
        true
      rescue Adapter::UnavailableType
        runner.validate
        runner.errors.add(:runner_type, "is not available yet") if runner.runner_type.present?
        false
      rescue ActiveRecord::RecordNotUnique
        runner.errors.add(:name, :taken)
        false
      end

      # `execution_mode` is set when the runner is created and never changed: its machines are
      # installed for it (runner-host-mode.md §3.1). Compared as the effective value, so a
      # runner made before the key existed stays a container runner, and writing the default is no change.
      # The runner's other validation errors are added too, so the person sees them all.
      def execution_mode_locked?(runner)
        return false unless runner.persisted? && runner.will_save_change_to_config?

        key = "execution_mode"
        stored = Infrastructure::ConfigSchema.value(runner.config_in_database || {}, key)
        return false if Infrastructure::ConfigSchema.value(runner.config, key) == stored

        runner.validate
        runner.errors.add(:config, "execution_mode_locked: execution_mode cannot be changed after the runner is created (it is #{stored})")
        true
      end
      private_class_method :execution_mode_locked?

      # A changed `reuse_policy` moves the runner's idle environments that no session holds to
      # teardown (runner-coder.md §18.5), in the transaction that saves the runner: both
      # happen or neither. Busy environments follow the new policy at their release.
      def save_with_idle_environments(runner)
        return runner.save unless runner.persisted? && runner.will_save_change_to_reuse_policy?

        Runner.transaction do
          saved = runner.save
          Adapter.for(runner).retire_idle_environments!(runner) if saved
          saved
        end
      end
      private_class_method :save_with_idle_environments

      # The first health check of a runner whose environments the platform makes, run as the
      # runner is created (runner-coder.md §12): its integration is checked at once, so the
      # page opens on `connected`, or on the reason it is not, and not on `pending`. A check
      # that fails is logged and left to the schedule: the runner is saved either way.
      def check_created!(runner)
        check_runner!(runner)
      rescue StandardError => e
        Rails.logger.error("[Runners::Core::Management] first health check of runner #{runner.id}: #{e.class}: #{e.message}")
        Sentry.capture_exception(e, extra: { runner_id: runner.id })
      end
      private_class_method :check_created!

      # -- The health check -------------------------------------------------------------

      # Checks every live runner (the schedule's activity): one that raises is logged and
      # counted, and does not stop the others. Answers how many were checked, how many
      # changed and how many failed.
      def check_health!(now: Time.current)
        counts = { checked: 0, changed: 0, failed: 0 }
        Runner.live.find_each do |runner|
          counts[:checked] += 1
          counts[:changed] += 1 if check_runner!(runner, now: now)
        rescue StandardError => e
          counts[:failed] += 1
          Rails.logger.error("[Runners::Core::Management] health of runner #{runner.id}: #{e.class}: #{e.message}")
          Sentry.capture_exception(e, extra: { runner_id: runner.id })
        end
        counts
      end

      # One runner's health from its type's check (DESIGN.md §2.5), applied under the
      # runner's lock, to the row as it is then: a runner disabled or revoked meanwhile
      # is left as it is. Answers whether the runner's status or reason changed; the
      # runner given is read again.
      def check_runner!(runner, now: Time.current)
        health = Adapter.for(runner).check_health(runner, now: now)
        changed = Runner.transaction { apply_health(Infrastructure::Store::Locks.runner_for_update!(runner.id), health) }
        runner.reload
        changed
      end

      # Moves the runner to the status the check found, when it differs. A runner that is
      # disabled, revoked or deleted is left as it is, and `pending` (no machine has ever
      # registered) says nothing new.
      def apply_health(runner, health)
        return false unless runner.status.to_sym.in?(RunnerStateMachine::HEALTH_STATES)
        return false if health.status == "pending"

        if runner.status == health.status
          return false if runner.status_reason == health.reason

          runner.refresh_status_reason!(health.reason)
          return true
        end

        case health.status
        when "connected" then runner.mark_connected!
        when "degraded" then runner.mark_degraded!(health.reason)
        when "unreachable" then runner.mark_unreachable!(health.reason)
        else raise ArgumentError, "unknown health status #{health.status.inspect}"
        end
        true
      end

      # -- The runner page --------------------------------------------------------------

      # The rows the runner page lists, by the type's answer: a `manual` runner's machines.
      # A runner whose type has no adapter yet lists nothing.
      def list_environments(runner)
        Adapter.for(runner).listed_environments(runner)
      rescue Adapter::UnavailableType
        RunnerEnvironment.none
      end

      # `{ busy:, total: }` of the runner's environments, or nil for a type that has none
      # to count. Counted over the loaded environments, so a list loads them with
      # `includes(:environments)`.
      def machine_counts(runner)
        Adapter.for(runner).machine_counts(runner)
      rescue Adapter::UnavailableType
        nil
      end
    end
  end
end
