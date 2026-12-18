# frozen_string_literal: true

require "shellwords"

module Runners
  module Adapters
    # A runner whose environments are Coder workspaces the platform creates through a
    # Coder integration, installs `aixle-runner` on, and deletes after the session
    # (`fresh`: docs/design/agent-runtimes/runner-coder.md §7, §8, §9). It supplies the
    # hooks of Provisioned; everything else is the base's.
    #
    # It reaches Coder through one seam, `Coder::Workspaces`, built from the runner's
    # integration (runner-layers.md §11.4), and maps what Coder raises: a pool with
    # nothing to give is a wait (`CapacityError`), a refusal or a failed build is a
    # `ProvisionError` with Coder's message. Inside this namespace `Coder` is this
    # class: the Coder services are `::Coder`.
    #
    # A method that does IO runs outside the environment's lock (`advance!`,
    # `teardown!` and `check_health` are outside methods, runner-layers.md §7.2), and
    # each result is saved under it.
    class Coder < Provisioned
      include Cleaning

      # `check_health` asks Coder to verify the integration's token at most this often.
      HEALTH_TEST_INTERVAL = 5.minutes
      # A held workspace's autostop deadline is moved to now + LEASE when less than
      # RENEW_BELOW remains. Coder refuses a deadline under 29 minutes ahead, so MIN_AHEAD
      # is that plus a minute, and RENEW_BELOW leaves room for a pass that fails
      # (runner-coder.md §19.3).
      LEASE = 60.minutes
      RENEW_BELOW = 40.minutes
      MIN_AHEAD = 30.minutes
      REASON_LIMIT = 255
      # The install's output kept in a failure message.
      OUTPUT_LIMIT = 400

      # What the runner's checks of a workspace exit with (CHECKS_COMMAND), each with the
      # message the session gets.
      CHECK_FAILURES = {
        20 => "This workspace is a container or a pod. Aixle coder runners support virtual-machine workspaces only",
        21 => "The workspace gives neither root nor passwordless sudo, which the runner service needs",
        22 => "The workspace has no systemd, which the runner service needs"
      }.freeze

      # One short command: a container or a pod, then the privilege to install a
      # service, then systemd (runner-coder.md §8.2). Run through `sh -c`, so the login
      # shell of the workspace does not matter.
      CHECKS_COMMAND = <<~SH.strip
        if [ -f /.dockerenv ] || [ -n "${KUBERNETES_SERVICE_HOST:-}" ] || { command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt --container --quiet; }; then exit 20; fi
        if [ "$(id -u)" -ne 0 ] && ! sudo -n true >/dev/null 2>&1; then exit 21; fi
        command -v systemctl >/dev/null 2>&1 || exit 22
        exit 0
      SH

      def self.type = "coder"

      def initialize(workspaces: nil)
        super()
        @workspaces = workspaces || ->(integration) { Workspaces.new(integration: integration) }
      end

      def capabilities(_runner) = Capabilities.new(provisionable: true, rebuildable: false)

      # -- What the type is, and how it is doing ----------------------------------------

      # The runner's health is the integration's (runner-coder.md §7.3): it is not
      # `connected` while its integration is inactive or in error, or while Coder does
      # not accept the integration's token or does not answer. The integration's own
      # state is read on every run; asking Coder is at most once in HEALTH_TEST_INTERVAL,
      # and only an answer that holds is kept (a rejected token is the integration's
      # `error`, which is read each time).
      def check_health(runner, now: Time.current)
        integration = runner.integration
        problem = integration_problem(integration)
        return health("unreachable", problem) if problem

        outcome = recent_outcome(runner, now) || verify!(runner, integration, now)
        case outcome["result"]
        when "active" then health("connected")
        when "not_authorized" then health("unreachable", integration_problem(integration.reload) || rejected_reason(integration))
        else health("unreachable", "Coder cannot be reached: #{outcome['message'].presence || 'no answer'}")
        end
      end

      # As a `manual` machine's: `:running` while the environment is heard, `:unknown`
      # after. Nothing here asks Coder, so a stopped workspace is told from a silent
      # service by the contact-loss grace alone (runner-coder.md §11).
      def observe(environment, now: Time.current)
        environment.heard?(now) ? :running : :unknown
      end

      # An `unreachable` runner takes no session; a `degraded` one does.
      def launch_refusal(runner, pick_from: nil)
        return nil unless runner.unreachable?

        reason = runner.status_reason.presence || "its Coder integration cannot be reached."
        Refusal.new(reason: Reasons::UNREACHABLE, message: "Runner \"#{runner.name}\" is unreachable: #{reason}")
      end

      def listed_environments(runner)
        runner.environments.includes(:current_session, runner: :integration).order(:id)
      end

      # Busy and total over the environments that are not `gone`, `failed` and
      # `tearing_down` ones included: they hold a place until they are deleted. `idle` is
      # the warm ones, which keep running and cost until they are taken or deleted
      # (runner-coder.md §18.5).
      def machine_counts(runner)
        live = runner.environments.reject(&:gone?)
        { busy: live.count(&:busy?), total: live.size, idle: live.count { |environment| environment.idle? && !environment.busy? } }
      end

      # -- The start path -----------------------------------------------------------

      # The row of an environment this runner makes for a session that finds none free:
      # `provisioning`, with no machine and no clock until the integration hands one over.
      def new_environment(_runner)
        { state: "provisioning", origin: "allocated", key: "coder-#{SecureRandom.hex(4)}" }
      end

      # Asks the integration for a machine for the environment, and writes its name.
      def provision(environment)
        allocate!(environment)
      end

      # The same ask again: the integration continues the machine it holds for the
      # environment, which may be another one than the last answer named.
      def prepare(environment)
        allocate!(environment)
      end

      # The runner's checks of the workspace, then the install (runner-coder.md §8.2). The
      # install runs once: its token is minted after the checks pass, and a step that finds
      # an unspent token knows an install began (Provisioned#install!).
      def inject_bootstrap(environment)
        workspaces = workspaces_for(environment)
        check_workspace!(workspaces, environment)
        script = install_script
        token = Infrastructure::Credentials::Tokens.mint_bound_registration!(environment)
        run_install!(workspaces, environment, token, script, host_sessions: Infrastructure::Gateway::HostMode.install?(environment.runner))
      end

      # What follows a session (runner-coder.md §18.2, §18.3). The policy is read now, so a
      # change made while the session ran applies to its release.
      #
      # - `fresh`, or an environment that is no longer idle: the base's, its teardown begins;
      # - a machine that is not heard: there is nothing to clean on a stopped or lost
      #   workspace, so the environment is retired;
      # - `reuse` and `reset`: cleaned (Cleaning#clean!), then idle with no hold, its
      #   workspace and Coder hold kept, unless the runner's policy changed while it was
      #   cleaned: then it is retired (§18.5). A cleaning that fails retires the
      #   environment: the workspace is deleted and the next session builds a new one.
      #
      # The caller runs the teardown of an environment this left `tearing_down`.
      def release!(environment, session, context)
        Infrastructure::Store::Transactions.none_open!("#{self.class.name}#release!")
        policy = Runner.reuse_policy_of(session.runner_id)
        current = RunnerEnvironment.find(environment.id)
        return super unless Runner.warm_policy?(policy) && current.idle?

        unless current.heard?
          return fail!(environment, "#{current.key} was not heard when session #{session.id} ended", holder: session)
        end

        case (cleaned = clean!(environment, session, context, policy: policy))
        when :cleaned then free_under_policy!(environment, session) { |now_policy| now_policy.to_s == policy.to_s }
        else fail!(environment, cleaned.fetch(:failed), holder: session)
        end
      end

      # The environment held by a session whose cleanup will never run. A warm one that is
      # heard gets the reset the way a `manual` machine's sweep sends it, and is freed or
      # retired by its answer; one that is not heard is retired at once. Any other begins
      # its teardown, as the base does.
      def settle_abandoned!(environment_id)
        Infrastructure::Store::Transactions.none_open!("#{self.class.name}#settle_abandoned!")
        environment = RunnerEnvironment.held_by_abandoned_session.find_by(id: environment_id)
        return :untouched if environment.nil?
        return super unless environment.idle? && Runner.warm_policy?(Runner.reuse_policy_of(environment.runner_id))

        if environment.heard?
          settle_abandoned_by_reset!(environment_id)
        else
          session = environment.current_session
          fail!(environment, "#{environment.key} was not heard while its session #{session.id} was abandoned", holder: session)
          :failed
        end
      end

      # A changed policy (runner-coder.md §18.5): the runner's idle environments that no
      # session holds begin their teardown, in the transaction that saves the runner. State
      # only: the reconciler's retries delete the workspaces. A busy environment follows the
      # new policy at its release.
      def retire_idle_environments!(runner)
        RunnerEnvironment.where(runner_id: runner.id).idle_unheld.order(:id).lock.each do |idle|
          environments.apply!(idle, :begin_teardown, reason: "The runner's reuse policy changed") if idle.may_begin_teardown?
        end
      end

      # Deletes the workspace the environment holds, through the integration, and ends
      # the environment when it is gone: `:gone` or `:pending`. A delete that Coder
      # refuses, or that cannot be asked, leaves the environment as it is: the
      # reconciler asks again (runner-coder.md §11).
      def teardown!(environment)
        answer = workspaces_for(environment).delete(environment)
        finish_teardown!(environment) if answer == :gone
        answer
      rescue ::Coder::Errors::OperationError, ::Coder::Errors::AuthenticationError, ::Coder::Errors::ConfigurationError => e
        Rails.logger.warn("[Runners::Adapters::Coder] environment #{environment.id}: delete not done: #{e.class}: #{e.message}")
        :pending
      end

      # Answers what the push came to: `Workspaces#extend_deadline`'s answer, or
      # `:unreachable` when Coder could not be asked or refused the call.
      def keep_alive!(environment, now: Time.current)
        outcome = workspaces_for(environment).extend_deadline(environment, lease: LEASE, renew_below: RENEW_BELOW,
                                                              min_ahead: MIN_AHEAD, now: now)
        Rails.logger.info("[Runners::Adapters::Coder] #{environment.key}: autostop deadline #{outcome}") unless %i[extended current].include?(outcome)
        outcome
      rescue ::Coder::Errors::OperationError, ::Coder::Errors::ConfigurationError, ::Coder::Errors::AuthenticationError => e
        Rails.logger.warn("[Runners::Adapters::Coder] #{environment.key}: autostop deadline not moved: #{e.class}: #{e.message.truncate(OUTPUT_LIMIT)}")
        :unreachable
      end

      private

      # The runner's lock is taken before the environment's, as everywhere else, so the
      # save of a policy change either commits before the settlement reads the policy, or
      # waits for it and then moves the environment it freed to teardown.
      def lock_runner_for_settlement(environment_id)
        runner_id = RunnerEnvironment.where(id: environment_id).pick(:runner_id)
        Infrastructure::Store::Locks.runner_shared!(runner_id) if runner_id
      end

      # An abandoned session's reset completed, which is the cleaning of either warm
      # policy. Only a runner that is no longer warm retires the environment instead.
      # Runs under the runner's lock and the environment's row lock (settle_abandoned_by_reset!).
      def free_cleaned!(environment, session)
        current = Runner.reuse_policy_of(environment.runner_id)
        return super if Runner.warm_policy?(current)

        retire_stale!(environment, session)
      end

      # Frees the environment the session holds when the runner's policy, read now under
      # the runner's lock, is one the block accepts (the policy the cleaning ran under);
      # else the cleaning is stale and the environment begins its teardown. No IO is done
      # under the locks.
      def free_under_policy!(environment, session)
        RunnerEnvironment.transaction do
          Infrastructure::Store::Locks.runner_shared!(environment.runner_id)
          if yield(Runner.reuse_policy_of(environment.runner_id))
            environments.free!(environment, session)
          else
            retire_stale!(environment, session)
          end
        end
      end

      def retire_stale!(environment, session)
        environments.locked(environment, holder: session) do |locked|
          environments.apply!(locked, :begin_teardown, reason: "The runner's reuse policy changed while it was cleaned") if locked.may_begin_teardown?
        end
      end

      def workspaces_for(environment)
        @workspaces.call(environment.runner.integration)
      end

      def allocate!(environment)
        result = workspaces_for(environment).allocate(environment)
        name = result.workspace[:workspace_name]
        record_external_id!(environment, name) if name.present? && name != environment.external_id
        result.ready? ? :ready : :pending
      rescue ::Coder::Errors::ExhaustedError => e
        raise ContainerRuntime::CapacityError.new(e.message, reason: Reasons::CAPACITY)
      rescue ::Coder::Errors::OperationError => e
        raise Errors::ProvisionError, e.message
      end

      def finish_teardown!(environment)
        environments.locked(environment) do |locked|
          environments.apply!(locked, :finish_teardown) if locked.tearing_down?
        end
      end

      # -- The install --------------------------------------------------------------

      def check_workspace!(workspaces, environment)
        result = run!(workspaces, environment, "the checks", timeout: Settings.runners.install_timeout,
                                                             command: "sh -c #{Shellwords.escape(CHECKS_COMMAND)}")
        code = result[:exit_code].to_i
        return if code.zero?
        return fail_with(CHECK_FAILURES.fetch(code)) if CHECK_FAILURES.key?(code)

        fail_with("The checks on workspace #{environment.external_id} could not run (exit #{code}): " \
                  "#{tail(result[:stderr].presence || result[:stdout])}")
      end

      def install_script
        pins = Infrastructure::Gateway::Release.pins
        version = pins.recommended_version&.to_s
        digests = version && Infrastructure::Gateway::Release.checksums(version)&.binaries
        fail_with("The platform recommends no runner version to install.") if digests.blank?

        Infrastructure::Gateway::InstallScript.render(version: version, gateway_url: Infrastructure::Gateway::Platform.gateway_url,
                                                      digests: digests)
      end

      def run_install!(workspaces, environment, token, script, host_sessions: false)
        name = environment.external_id
        arguments = "--token #{Shellwords.escape(token)} --name #{Shellwords.escape(name)}"
        arguments += " --host-sessions" if host_sessions
        command = "if [ \"$(id -u)\" -eq 0 ]; then sh -s -- #{arguments}; else sudo -n sh -s -- #{arguments}; fi"
        timeout = Settings.runners.install_timeout.to_i
        result = run!(workspaces, environment, "the install", timeout: timeout, command: command, stdin_data: script, secret: token,
                                                              interrupted: "The install on workspace #{name} was interrupted")

        code = result[:exit_code].to_i
        return if code.zero?
        fail_with("The install on workspace #{name} did not finish within #{timeout} s") if code == 124

        output = redact(result[:stderr].presence || result[:stdout], token)
        fail_with("The install on workspace #{name} failed (exit #{code}): #{tail(output)}")
      end

      # One command on the workspace. A call that cannot be made or is cut off fails the
      # attempt, with `interrupted` as its message when the caller gives one.
      def run!(workspaces, environment, what, interrupted: nil, secret: nil, **options)
        workspaces.exec!(environment, **options)
      rescue ::Coder::Errors::CommandError, ::Coder::Errors::OperationError, ::Coder::Errors::AuthenticationError,
             ::Coder::Errors::ConfigurationError => e
        detail = redact(e.message, secret)
        fail_with(interrupted ? "#{interrupted}: #{detail}" : "Could not run #{what} on workspace #{environment.external_id}: #{detail}")
      end

      def fail_with(message) = raise(Errors::ProvisionError, message)

      def redact(text, secret)
        secret.present? ? text.to_s.gsub(secret, "[redacted]") : text.to_s
      end

      def tail(text) = text.to_s.strip.lines.last(5).join.strip.truncate(OUTPUT_LIMIT)

      # -- The health check -----------------------------------------------------------

      def integration_problem(integration)
        return nil if integration.active?

        what = integration.error? ? "in error: #{integration.settings.to_h['error'].presence || 'no reason recorded'}" : "inactive"
        "Coder integration \"#{integration.name}\" is #{what}. Reconnect it, or pick another runner.".truncate(REASON_LIMIT)
      end

      def rejected_reason(integration)
        "Coder integration \"#{integration.name}\" rejected its token. Replace the token.".truncate(REASON_LIMIT)
      end

      def recent_outcome(runner, now)
        stamp = runner.health.to_h
        checked = Time.zone.parse(stamp["checked_at"].to_s)
        stamp if checked && checked > now - HEALTH_TEST_INTERVAL && stamp["result"].in?(%w[active unreachable])
      end

      # Asks Coder through the seam; keeps the answer when it holds for a while.
      def verify!(runner, integration, now)
        answer = @workspaces.call(integration).test_connection
        result = if answer[:status] == :active then "active"
        elsif answer[:error] == "not_authorized" then "not_authorized"
        else "unreachable"
        end
        outcome = { "checked_at" => now.iso8601, "result" => result, "message" => answer[:message].to_s.truncate(REASON_LIMIT) }
        runner.record_health!(outcome) if result != "not_authorized"
        outcome
      end

      def health(status, reason = nil) = Health.new(status: status, reason: reason&.truncate(REASON_LIMIT))
    end
  end
end
