# frozen_string_literal: true

# ScanDeadContainersActivity
# Watchdog for agent containers that died without telling anyone.
#
# Agent pods are bare pods with `restartPolicy: Never` and no owning controller
# (ContainerRuntime::KubernetesRuntime#build_pod), so when their node dies the pods
# die with it — and nothing in the app notices. The session stays `ready` forever,
# its container workflow keeps awaiting `container_finished` (23-hour signal
# timeout), and the linked StepRun stays `running` with a frozen `updated_at`. In
# production a single node OOM stranded ten sessions this way, the oldest for 16
# hours.
#
# This sweep closes the loop: it asks the runtime whether each active session's
# container is still there, and drives the ones that are not through the existing
# `fail` path (Sessions::Lifecycle.fail → container_finished → cleanup phase →
# CompleteStepActivity), which is what fails the step and reclaims the pod,
# Service, IngressRoute and Middlewares.
#
# Two guards keep it from firing on healthy sessions:
#
#   MIN_AGE            — a pod that has not been created yet is not a dead pod.
#   CONFIRMATION_DELAY — one look is not enough. The normal teardown path
#                        (ContainerStrategies::BaseStrategy#cleanup) stops and
#                        removes the container while the session is still `ready`
#                        and only transitions it afterwards, so for a few seconds a
#                        perfectly healthy completion is indistinguishable from a
#                        dead node. A session is only failed when it looked dead
#                        twice, CONFIRMATION_DELAY apart.
module Activities
  module Session
    class ScanDeadContainersActivity < Base
      # Runtime answers that mean "the agent is gone". `:starting` (pod Pending,
      # docker "created") and `:unknown` (control plane unreachable) never qualify —
      # see ContainerRuntime::BaseRuntime#container_status.
      DEAD_STATUSES = %i[missing terminated].freeze
      ALIVE_STATUSES = %i[running starting].freeze

      # A pod can sit Pending for a while (scheduling, image pull) and reports
      # `:starting` while it does, so this is belt-and-braces rather than the main
      # defence: it only has to cover the moment between persisting `container_id`
      # and the runtime being able to answer for it at all.
      MIN_AGE = 2.minutes

      # Comfortably longer than a normal teardown (stop with a 5s grace, remove,
      # transition — seconds), and short enough that a genuinely dead session is
      # failed within ~3 minutes instead of hanging for a day.
      CONFIRMATION_DELAY = 2.minutes

      MARKER_KEY = "container_dead_since"

      MESSAGES = {
        missing: "Agent container vanished: the container runtime no longer knows this container. " \
                 "Its node most likely died or the pod was evicted.",
        terminated: "Agent container is no longer running: it exited before the session finished. " \
                    "Its node most likely died, or the container was killed (out of memory, eviction)."
      }.freeze

      def run(_input = nil)
        checked = 0
        failed = 0

        candidate_sessions.find_each do |session|
          checked += 1
          next if bringing_up?(session)

          # A machine that is not heard is asked nothing: that case belongs to
          # the grace (Runners::Core::Allocation.scan_contact!), not to this scan.
          contact = scan_contact(session)
          unless contact == :heard
            clear_marker(session)
            failed += 1 if contact == :failed
            next
          end

          # A runner session's ops are capped, so a machine that does not answer
          # cannot hold up the sweep.
          runtime = ContainerRuntime.for_session(session, op_timeout: Settings.runners.scan_op_timeout)
          status = runtime.container_status(session.container_id)

          if DEAD_STATUSES.include?(status)
            failed += 1 if confirm_or_mark(session, status, runtime)
          elsif ALIVE_STATUSES.include?(status)
            clear_marker(session)
          end
        rescue StandardError => e
          log(:warn, "Failed to check session #{session.id}: #{e.message}")
        end

        { checked: checked, failed: failed }
      end

      private

      # `:heard` for a session whose machine its runner's adapter can see (the scan asks
      # the runtime) or that is not on a runner; else what the contact check did:
      # `:waiting`, or `:failed` once the machine was not heard for the grace. An
      # environment the platform is still bringing up has never been heard: see #bringing_up?.
      def scan_contact(session)
        environment = session.runner_environment
        return :heard if session.runner_id.nil? || environment.nil?

        Runners::Core::Allocation.scan_contact!(session, environment)
      end

      # The session's environment is one the platform is still bringing up
      # (`provisioning`, `booting`). It has never been heard and has no container,
      # so it is not lost: the boot timeout owns that window (runner-coder.md §15).
      def bringing_up?(session)
        environment = session.runner_environment
        session.runner_id.present? && environment.present? && environment.being_built?
      end

      def candidate_sessions
        TerminalSession
          .container_up
          .where.not(container_id: [ nil, "" ])
          .where("COALESCE(started_at, created_at) < ?", MIN_AGE.ago)
      end

      # First sighting only records the time; the session is failed on a later
      # sighting, once CONFIRMATION_DELAY has passed and it is still both dead and
      # active. Returns true when the session was failed.
      def confirm_or_mark(session, status, runtime)
        first_seen = marker_at(session)

        if first_seen.nil?
          mark_dead(session)
          return false
        end

        return false if first_seen > CONFIRMATION_DELAY.ago
        return false unless session.reload.container_up?

        Sessions::Lifecycle.fail(session, error_message: failure_message(session, status, runtime))
        log(:info, "Failed session #{session.id}: container #{status}")
        true
      end

      def failure_message(session, status, runtime)
        return MESSAGES.fetch(status) unless status == :terminated

        describe_termination(runtime.container_termination(session.container_id)) || MESSAGES.fetch(status)
      end

      def describe_termination(termination)
        return nil if termination.blank?

        reason, exit_code, message, limit = termination.values_at(:reason, :exit_code, :message, :memory_limit)
        case reason
        when "OOMKilled"
          "Agent container ran out of memory and was killed (OOMKilled#{", memory limit #{limit}" if limit}). " \
            "Something it ran (a test suite, a build, a database) needed more memory than the container is allowed."
        when "Evicted"
          [ "Agent container was evicted from its node.", message ].compact.join(" ")
        else
          return nil if exit_code.nil? && reason.nil?

          detail = [ ("exit code #{exit_code}" unless exit_code.nil?), reason ].compact.join(", ")
          [ "Agent container stopped before the session finished (#{detail}).", message ].compact.join(" ")
        end
      end

      def marker_at(session)
        raw = session.metadata&.dig(MARKER_KEY)
        return nil if raw.blank?

        Time.zone.parse(raw.to_s)
      rescue ArgumentError, TypeError
        nil
      end

      def mark_dead(session)
        session.merge_jsonb!(:metadata, MARKER_KEY => Time.current.iso8601)
        log(:info, "Session #{session.id} looks dead; re-checking in #{CONFIRMATION_DELAY.inspect}")
      end

      # A container that came back (or was never really gone — a flapping API read)
      # drops its marker, so confirmation always means two dead sightings with
      # nothing alive in between.
      def clear_marker(session)
        return unless session.metadata.is_a?(Hash) && session.metadata.key?(MARKER_KEY)

        session.remove_jsonb_keys!(:metadata, MARKER_KEY)
      end
    end
  end
end
