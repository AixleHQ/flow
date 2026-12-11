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

      # The runner types the form offers, with each type's config schema and what it can do,
      # shaped for the page.
      def runner_types
        type_catalog.map do |entry|
          entry.merge(
            config_schema: DeepKeyCamelizer.verbatim(entry[:config_schema]),
            DeepKeyCamelizer::PRESERVE_MARKER => [ "configSchema" ]
          )
        end
      end

      # The same catalog as plain data, for a caller that is not a page (the personal MCP
      # tools): the type, its config schema as the schema writes it, and what it can do.
      def type_catalog
        Adapter.available_types.map do |runner_type|
          adapter = Adapter.for_type(runner_type)
          {
            runner_type: runner_type,
            config_schema: adapter.config_schema,
            capabilities: adapter.capabilities(Runner.new(runner_type: runner_type)).to_h
          }
        end
      end

      # The attributes a person may set from the form (DESIGN.md §3.2), from the request's
      # parameters. See #permitted_attributes.
      def form_attributes(params, creating:)
        runner = params.require(:runner)
        permitted_attributes(
          runner.permit(:name, :max_concurrency, :max_environments, :reuse_policy, :runner_type, :integration_id).to_h.symbolize_keys
                .merge(runner.key?(:config) ? { config: config(runner[:config]) } : {}),
          creating: creating
        )
      end

      # The attributes a caller may set on a runner, from a plain hash with symbol keys: the
      # name, the limits, the reuse policy and the config, and the type and the integration
      # only when the runner is created (`creating`). They never change afterwards.
      def permitted_attributes(attributes, creating:)
        allowed = %i[name max_concurrency max_environments reuse_policy config]
        allowed += %i[runner_type integration_id] if creating
        attributes.to_h.symbolize_keys.slice(*allowed)
      end

      # The events `transition` serves. The others of the state machine (`revoke`, the health
      # events) have their own paths: a revoke goes through `revoke_runner!`, with its cleanup.
      TRANSITION_EVENTS = %i[disable enable].freeze

      # Fires the runner's state event (`disable`, `enable`) when its status allows it. False,
      # with the runner untouched, when it does not: the caller words the refusal. Any other
      # event is a programming error and raises ArgumentError.
      def transition(runner, event)
        raise ArgumentError, "transition serves #{TRANSITION_EVENTS.join(' and ')}, not #{event.inspect}" unless TRANSITION_EVENTS.include?(event.to_sym)

        return false unless runner.public_send(:"may_#{event}?")

        runner.public_send(:"#{event}!")
        true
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
        return false unless runner.live?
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
