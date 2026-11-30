# frozen_string_literal: true

module Runners
  module Core
    # A machine joining and leaving its runner, and a runner leaving
    # (docs/design/agent-runtimes/runner-layers.md §3, §9, DESIGN.md §5.2, §6.2, §6.3,
    # runner-coder.md §8.4): the token an operator installs a machine with, the
    # registration that spends it, the check-in, the refresh of credentials, the end of an
    # environment's registration, and the Revoke or Delete of a runner.
    #
    # Each method takes named parameters, never the request: the gateway checks the
    # headers and the body's shape and maps the body to them. Refusals are raised as
    # Infrastructure::Credentials::Refused, which the gateway maps to its status. Each
    # one that changes state opens the transaction, then runs the IO as its next
    # statements: the adapter's teardown, then the relay's signals (§7.1). What depends
    # on the runner type is a method of its adapter.
    module Registration
      Result = Data.define(:environment, :pair)
      CheckInResult = Data.define(:environment, :config, :update)

      # One platform's binary: where the platform serves it and its digest.
      Binary = Data.define(:platform, :url, :sha256)
      # "Add machine": the token, shown once, and what the install instructions need.
      Issued = Data.define(:token, :expires_at, :gateway_url, :version, :binaries)

      # The keys of a check-in's report that are recorded, when the body has them.
      REPORTED = %w[os arch facts].freeze

      module_function

      # This platform's own canonical URL (the one the app's mailers and integrations
      # use): what the instructions and the install script send the live token to.
      def gateway_url
        "#{Settings.protocol}://#{Settings.domain}"
      end

      # "Add machine" on a runner's page (DESIGN.md §6.3): a single-use registration
      # token and what the operator's copy-paste sequence needs around it, the
      # recommended runner version and, for each platform, the URL of its binary on this
      # platform's own host and its SHA-256 from the pins. A runner that is revoked or
      # deleted is refused with `runner_revoked`, under the runner's lock. The runner
      # release is checked first, so no token is minted for a request that is refused.
      def issue_token!(runner, gateway_url:, created_by: nil)
        version = Infrastructure::Gateway::Release.pins.recommended_version&.to_s
        binaries = version ? binaries_for(version, gateway_url) : []
        if binaries.empty?
          raise Infrastructure::Credentials::Refused.new("no_runner_release", "The platform recommends no runner version to install.")
        end

        adapter = adapter_for_registration(runner)
        token = RunnerCredential.transaction do
          Infrastructure::Store::Locks.live_runner_shared!(runner.id)
          adapter.issue_registration!(runner, created_by: created_by)
        end
        Issued.new(token: token, expires_at: RunnerCredential.find_by_token(token, kind: :registration).expires_at,
                   gateway_url: gateway_url, version: version, binaries: binaries)
      end

      # `credential` is the registration token's row, already checked by the gateway.
      # It is checked again under its lock, so two machines racing on one token create
      # one environment, and the runner is locked before it, so a concurrent revocation
      # either refuses this registration or revokes the pair it issued. The order is the
      # one of every issuer and revoker: runner, environment (the row the token is
      # bound to, if the type has one), credential.
      #
      # The checks run after the gateway's, in the order of PROTOCOL.md §5.1, and the
      # token is spent only by a registration that passes them all: the machine is saved
      # with its name stripped, whose validations refuse a name blank once stripped or a
      # value over its column with `invalid_registration`. `runner_version` and
      # `protocol_version` are the ones the machine runs and speaks. `remote_ip` is the
      # address the request came from, recorded once as the machine's `first_seen_ip`;
      # the machine's `created_by` is the user who minted the token. `auto_update: false`
      # is a machine configured with `--no-auto-update` (DESIGN.md §14.4): it is never
      # offered an update.
      def register!(credential, name:, os:, arch:, facts:, auto_update:, runner_version:, protocol_version:, remote_ip: nil)
        adapter = Adapter.for(credential.runner)
        result = RunnerCredential.transaction do
          Infrastructure::Store::Locks.live_runner_shared!(credential.runner_id)
          target = adapter.lock_registration_target!(credential)
          credential.lock!
          if credential.used? || credential.revoked? || credential.expired?
            raise Infrastructure::Credentials::Refused.new("invalid_token", "The registration token is used, revoked or expired.")
          end

          attributes = { display_name: name.to_s.strip, os: os, arch: arch, facts: facts, auto_update: auto_update,
                         runner_version: runner_version, protocol_version: protocol_version, first_seen_ip: remote_ip }
          environment = adapter.register_machine!(credential, target, attributes)
          credential.update!(used_at: Time.current, runner_environment: environment)
          Result.new(environment: environment, pair: Infrastructure::Credentials::Tokens.issue_pair!(environment))
        end
        # The machine's first sign of life, once the registration has committed: it writes
        # the runner's row, which another registration holds `FOR SHARE` while it waits for
        # this token's row, so inside the transaction two machines racing for one token
        # would deadlock.
        Infrastructure::Gateway::Liveness.record!(runner_id: result.environment.runner_id, environment_id: result.environment.id)
        result
      end

      # A machine's host runner reporting itself after a start (DESIGN.md §6.2;
      # PROTOCOL.md §5.9). Records the version the machine runs, and the os, arch and
      # facts it reports (a key the report lacks leaves the recorded value as it is),
      # under the environment's row lock, and answers what the runner needs back: the
      # config, and the update the platform offers it under the rule of the `GET ops`
      # answer without ops: only while the machine holds no session, only towards the
      # recommended version, and never to a machine that opted out.
      #
      # A machine that reports a failed preflight (no reachable Docker daemon, too little
      # disk) cannot run a session: its environment fails, with the failure for people in
      # its reason (DESIGN.md §8, "Prerequisites missing"), through its adapter, which does
      # what its type does with a failed environment. Its credentials stop working with
      # it, so a later check-in, with or without the failure, is refused and does not
      # bring it back. Otherwise the adapter's `check_in!` moves a platform-made
      # environment on (runner-coder.md §8.4).
      def check_in!(environment, runner_version:, protocol_version:, report: {})
        Infrastructure::Store::Transactions.none_open!("Core::Registration.check_in!")
        adapter = Adapter.for(environment.runner)
        held_before = environment.current_session_id
        failed = RunnerEnvironment.transaction do
          # Read fresh: an unregistration that committed since the gateway's check is
          # seen here, and the machine records nothing.
          Infrastructure::Store::Environments.locked(environment) do |locked|
            if locked.out_of_service?
              raise Infrastructure::Credentials::Refused.new("invalid_token", "The token is unknown, used, revoked or expired.")
            end

            attributes = report.slice(*REPORTED).merge("runner_version" => runner_version, "protocol_version" => protocol_version)
            unless locked.update(attributes)
              raise Infrastructure::Credentials::Refused.new("invalid_check_in", locked.errors.full_messages.to_sentence)
            end

            held_before = locked.current_session_id
            failure = locked.preflight_failure
            if failure
              adapter.fail!(locked, "#{locked.label} cannot run sessions: #{failure}")
            else
              adapter.check_in!(locked)
            end
            failure.present?
          end
        end

        # The answer returns the row's state and Release.update_for reads its hold.
        environment.reload
        if failed
          adapter.teardown!(environment)
          Infrastructure::Relay::Signals.hold_changed(environment.id, held_before)
        end
        CheckInResult.new(environment: environment, config: config,
                          update: Infrastructure::Gateway::Release.update_for(environment, runner_version: runner_version))
      end

      # What the platform tells a runner about its limits. It is for the runner's log:
      # each upload slot of an op carries the `max_bytes` that binds that upload
      # (Gateway::ResultUploads). `tunnel` is there only when the platform offers the
      # interactive tunnel (Relay::TunnelTicket.config): it tells the runner when to
      # connect to the relay.
      def config
        { "upload_max_bytes" => Infrastructure::Gateway::ResultUploads.limit,
          "tunnel" => Infrastructure::Relay::TunnelTicket.config }.compact
      end

      # `POST /runner/v1/token` (DESIGN.md §6.2, §9.2): the refresh token is spent on a
      # new pair of the same family. A refresh token presented a second time means two
      # holders have it, so the whole family is revoked and the environment fails
      # through its adapter, held by no session, with the reason in `state_reason` for
      # people; the revocation and the failure commit together, before the refusal is
      # raised, and the adapter's teardown follows them.
      def refresh!(credential)
        Infrastructure::Store::Transactions.none_open!("Core::Registration.refresh!")
        adapter = held_before = nil
        result = RunnerCredential.transaction do
          rotation = Infrastructure::Credentials::Rotation.rotate_pair!(credential)
          if rotation.reuse_detected?
            adapter = Adapter.for(rotation.environment.runner)
            held_before = rotation.environment.current_session_id
            adapter.fail!(rotation.environment, Infrastructure::Credentials::Rotation::REUSE_DETECTED)
          end
          rotation
        end

        if result.reuse_detected?
          adapter.teardown!(result.environment)
          Infrastructure::Relay::Signals.hold_changed(result.environment.id, held_before)
          raise Infrastructure::Credentials::Refused.new(
            "credential_reuse_detected", "This refresh token was already used; the machine's credentials are revoked."
          )
        end
        raise Infrastructure::Credentials::Refused.new("invalid_token", "The refresh token is revoked or expired.") unless result.rotated?

        result.pair
      end

      # What `aixle-runner unregister` does, and what a Revoke of the machine does
      # (DESIGN.md §9.3): the environment's registration ends, through its adapter
      # (`Adapter#end_registration!`, runner-coder.md §6.1), whatever its type, and then
      # what leaving takes, its teardown and the relay's signals. `ended_by` is how the
      # message to a live session says the machine left: `aixle-runner unregister` from
      # the machine, or a Revoke on the runner page. False for an environment that is
      # already `gone`, which has nothing left to end.
      def end_registration!(environment, ended_by: RunnerEnvironmentStateMachine::UNREGISTERED)
        Infrastructure::Store::Transactions.none_open!("Core::Registration.end_registration!")
        return false if RunnerEnvironment.gone.exists?(environment.id)

        end_one!(Adapter.for(environment.runner), environment, ended_by)
        true
      end

      # A runner's Revoke (DESIGN.md §9.3). The first step is one transaction: the runner
      # is revoked and so is every credential of it, after the status UPDATE has locked
      # the runner's row, so no pair issued concurrently survives (issuers lock that row
      # first). The second step ends what the runner had running, and commits on its own,
      # one session and one environment at a time (`finish_pending_retirements!` recovers
      # a crash between the two).
      def revoke_runner!(runner)
        Infrastructure::Store::Transactions.none_open!("Core::Registration.revoke_runner!")
        RunnerCredential.transaction do
          runner.revoke! if runner.may_revoke?
          Infrastructure::Credentials::Revocation.revoke_all!(runner)
        end
        end_runner_work!(runner)
      end

      # A runner's Delete: a soft delete that revokes in the same write, so a deleted
      # runner is revoked in the data and not only in reads, and then the same second
      # step as a Revoke.
      def delete_runner!(runner)
        Infrastructure::Store::Transactions.none_open!("Core::Registration.delete_runner!")
        RunnerCredential.transaction do
          runner.revoke if runner.may_revoke?
          runner.deleted_at = Time.current
          runner.save!
          Infrastructure::Credentials::Revocation.revoke_all!(runner)
        end
        end_runner_work!(runner)
      end

      # The recovery of the second step of a retirement, for a crash between the two:
      # every environment that is not `gone` under a runner that is revoked or deleted
      # ends its registration, and the sessions of that runner end, as the retirement
      # did. Idempotent, and run by the schedule of the sweep of abandoned sessions. An
      # environment being torn down is the type's reconciler's. Answers how many runners
      # it looked at.
      def finish_pending_retirements!
        pending = RunnerEnvironment.not_gone.where.not(state: "tearing_down").select(:runner_id)
        runners = Runner.retired.where(id: pending).to_a
        runners.each { |runner| end_runner_work!(runner) }
        runners.size
      end

      # -- Private steps ----------------------------------------------------------------

      def adapter_for_registration(runner)
        Adapter.for(runner)
      rescue Adapter::UnavailableType
        # A type with no adapter yet registers no machines.
        raise Infrastructure::Credentials::Refused.new("runner_not_manual", "Only a manual runner registers machines.")
      end
      private_class_method :adapter_for_registration

      # The binaries the platform serves for `version`, from its own release endpoint
      # (GET /runner/v1/releases/:version/:platform), which redirects to the release asset.
      def binaries_for(version, gateway_url)
        Infrastructure::Gateway::Release::PLATFORMS.filter_map do |platform|
          pinned = Infrastructure::Gateway::Release.binary(version, platform)
          pinned && Binary.new(platform: platform, sha256: pinned.sha256,
                               url: "#{gateway_url}/runner/v1/releases/#{ERB::Util.url_encode(version)}/#{platform}")
        end
      end
      private_class_method :binaries_for

      # One environment's registration ends through its adapter, then what leaving
      # takes: its teardown, and the relay is told its hold went (if it held a session)
      # and that it was revoked.
      def end_one!(adapter, environment, ended_by)
        held = adapter.end_registration!(environment, ended_by: ended_by)
        adapter.teardown!(environment)
        Infrastructure::Relay::Signals.machine_session(environment.id, nil) if held
        Infrastructure::Relay::Signals.machine_revoked(environment.id)
      end
      private_class_method :end_one!

      # What a runner's retirement does to the sessions that name it (DESIGN.md §9.3): a
      # session that runs on one of its machines fails with the revoked message, and one
      # that waits for a machine ends with the message a launch gives for a revoked runner.
      # Nothing stays in `finishing` or waiting because its runner was revoked. A machine
      # that held one of those sessions stops holding it, so the session's cleanup finds
      # the machine absent and releases its admission at once, instead of waiting for ops
      # that a revoked runner never answers (PROTOCOL.md §9). Every environment of the
      # runner then ends its registration through its adapter, whatever its type: a
      # `manual` machine becomes `gone`.
      def end_runner_work!(runner)
        held = RunnerEnvironment.where(runner_id: runner.id).holding_session.pluck(:current_session_id)
        # The relay closes the connection of every machine of the runner (4001).
        RunnerEnvironment.where(runner_id: runner.id).pluck(:id).each { |id| Infrastructure::Relay::Signals.machine_revoked(id) }

        # A session that holds no machine and is not past its launch is waiting for one,
        # whatever its state says: `running` is set before a machine is taken.
        TerminalSession.where(runner_id: runner.id).not_ended.find_each do |session|
          end_session(runner, session, running: held.include?(session.id) || session.launched?)
        rescue StandardError => e
          # One session that cannot end must not keep the others waiting.
          Rails.logger.error("[Runners::Core::Registration] session #{session.id} of runner #{runner.id}: #{e.class}: #{e.message}")
          Sentry.capture_exception(e, extra: { runner_id: runner.id, session_id: session.id })
        end
        end_environments!(runner)
      end
      private_class_method :end_runner_work!

      # Every environment of the runner that is not `gone` ends its registration through
      # its adapter (runner-coder.md §6.1, D50), after its session ended with the
      # runner's own message. A `manual` machine becomes `gone`, its credentials revoked,
      # with no `runner_revoked` refusal: the lock path accepts a retired runner.
      def end_environments!(runner)
        # A type with no adapter yet has no environment to end.
        adapter = Adapter.for(runner)
        RunnerEnvironment.where(runner_id: runner.id).not_gone.order(:id).each do |environment|
          end_one!(adapter, environment, RunnerEnvironmentStateMachine::REVOKED)
        rescue StandardError => e
          # One environment that cannot end must not keep the others waiting.
          Rails.logger.error("[Runners::Core::Registration] environment #{environment.id} of runner #{runner.id}: #{e.class}: #{e.message}")
          Sentry.capture_exception(e, extra: { runner_id: runner.id, runner_environment_id: environment.id })
        end
      rescue Adapter::UnavailableType
        nil
      end
      private_class_method :end_environments!

      def end_session(runner, session, running:)
        if running
          let_go_id = Infrastructure::Store::Environments.let_go!(session)
          Infrastructure::Relay::Signals.machine_session(let_go_id, nil) if let_go_id
        end
        # A compare-and-set: a session that finished or was cancelled meanwhile keeps its outcome.
        Sessions::Lifecycle.fail_if(session, error_message: retired_message(runner, session, running))
      end
      private_class_method :end_session

      def retired_message(runner, session, running)
        return "Runner \"#{runner.name}\" was revoked, so the session running on it ended." if running

        pick_from = session.workflow_step? ? "on the workflow" : "for the session"
        Infrastructure::Store::RunnerStatus.check!(runner, pick_from)
        "Runner \"#{runner.name}\" is revoked. Pick another runner #{pick_from}."
      rescue Errors::Refused => e
        e.message
      end
      private_class_method :retired_message
    end
  end
end
