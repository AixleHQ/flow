# frozen_string_literal: true

module RunnerGateway
  module V1
    # The runner gateway, `/runner/v1/*` (docs/design/agent-runtimes/DESIGN.md
    # §6): the JSON API `aixle-runner` calls. No cookie session and no CSRF:
    # every request carries `Authorization: Bearer <token>`,
    # `X-Aixle-Runner-Protocol: 1` and `X-Aixle-Runner-Version: <semver>`.
    # It is served by its own Puma (config/puma_runner_gateway.rb) so that held
    # long-polls never take the UI's threads.
    #
    # Every authenticated request re-checks, in this order: the token, the
    # runner's status (revoked or deleted answers 401, cached for at most
    # STATUS_TTL so a revocation lands within seconds) and the external_runners
    # flag for the runner's company (403 runners_disabled, which leaves the
    # credentials valid, §9.3).
    #
    # The protocol versions accepted are the platform's pins, the
    # `runners.release` block of config/settings.yml (Runners::Infrastructure::Gateway::Release, §14.2).
    #
    # The controllers handle transport: they check the headers, the token and
    # the body's shape against its protocol schema, and map the body to the
    # named parameters of a service, which never sees the request. A service
    # makes the domain checks and raises each refusal as
    # Runners::Infrastructure::Credentials::Refused, which `rescue_from` maps to its status
    # through REFUSAL_STATUS; the controllers' own refusals use the same codes
    # (docs/architecture/implementation-patterns.md, "Error Handling").
    class ApplicationController < ActionController::API
      STATUS_TTL = 5.seconds

      # runner_environments.runner_version (RunnerEnvironment's validation).
      RUNNER_VERSION_MAX_LENGTH = 255

      REFUSAL_STATUS = {
        "invalid_token" => :unauthorized,
        "credential_reuse_detected" => :unauthorized,
        "runner_revoked" => :unauthorized,
        "runner_version_unsupported" => :bad_request,
        "invalid_registration" => :unprocessable_entity,
        "invalid_check_in" => :unprocessable_entity,
        "not_found" => :not_found,
        "no_session" => :conflict
      }.freeze

      wrap_parameters false

      before_action :check_protocol

      rescue_from Runners::Infrastructure::Credentials::Refused do |refusal|
        refuse(REFUSAL_STATUS.fetch(refusal.reason), refusal.reason, refusal.message)
      end

      private

      # A spent refresh token passes the token check, so that
      # Runners::Core::Registration.refresh! sees a second use of one. An access
      # token's first accepted use is recorded: it ends the retry window of the
      # refresh that issued it (Runners::Infrastructure::Credentials::Rotation.retry?). An access token
      # that a retry of that refresh revoked since it was read is refused here.
      def authenticate(kind)
        @credential = if kind == :refresh
          Runners::Infrastructure::Credentials::Tokens.refreshable(bearer_token)
        else
          Runners::Infrastructure::Credentials::Tokens.usable(bearer_token, kind: kind)
        end
        return refuse(:unauthorized, "invalid_token", "The token is unknown, used, revoked or expired.") if @credential.nil?
        return refuse(:unauthorized, "runner_revoked", "The runner is revoked or deleted.") unless runner_live?(@credential.runner_id)

        unless Feature.enabled?(:external_runners, company: @credential.company)
          return refuse(:forbidden, "runners_disabled", "External runners are turned off for this company.")
        end

        if @credential.access? && !Runners::Infrastructure::Credentials::Tokens.record_use!(@credential)
          return refuse(:unauthorized, "invalid_token", "The token is unknown, used, revoked or expired.")
        end

        record_heartbeat if kind == :access
      end

      # Every authenticated request of a machine is a sign of life (§6.2),
      # written at most once per Runners::Infrastructure::Gateway::Liveness::RECORD_EVERY. A refresh
      # records it once the token is rotated (TokensController): a spent one
      # that is reused proves nothing about the machine.
      def record_heartbeat
        Runners::Infrastructure::Gateway::Liveness.record!(runner_id: @credential.runner_id, environment_id: @credential.runner_environment_id)
      end

      def runner_live?(runner_id)
        Rails.cache.fetch("runner_gateway/runner_live/#{runner_id}", expires_in: STATUS_TTL) do
          Runner.not_retired.exists?(id: runner_id)
        end
      end

      def bearer_token
        request.authorization.to_s[/\ABearer (\S+)\z/, 1]
      end

      def runner_version
        request.headers["X-Aixle-Runner-Version"].to_s
      end

      def protocol_version
        request.headers["X-Aixle-Runner-Protocol"].to_s
      end

      def check_protocol
        protocol = protocol_version
        unless Runners::Infrastructure::Gateway::Release.protocol_supported?(protocol)
          return refuse(:bad_request, "unsupported_protocol",
                        "This gateway speaks runner protocol #{Runners::Infrastructure::Gateway::Release.protocol_supported.join(', ')}, and the " \
                        "request asked for #{protocol.empty? ? 'none' : protocol.first(16).inspect}. Update aixle-runner.")
        end
        return if Runners::Infrastructure::Gateway::Version.valid?(runner_version)

        refuse(:bad_request, "invalid_runner_version", "X-Aixle-Runner-Version must be a semantic version (SemVer 2.0).")
      end

      # `register` only, after the token (PROTOCOL.md §5.1, steps 1 and 2): a
      # runner version over 255 characters, which the machine could not
      # record, is `invalid_registration` whatever the pins say, and then a
      # runner below the platform's min_version is refused with the upgrade
      # message.
      def check_registration_version
        if runner_version.length > RUNNER_VERSION_MAX_LENGTH
          return refuse(:unprocessable_entity, "invalid_registration",
                        "X-Aixle-Runner-Version must be at most #{RUNNER_VERSION_MAX_LENGTH} characters.")
        end
        return unless Runners::Infrastructure::Gateway::Release.unsupported_version?(runner_version)

        refuse(:bad_request, "runner_version_unsupported",
               "aixle-runner #{runner_version} is no longer supported (minimum #{Runners::Infrastructure::Gateway::Release.min_version}). " \
               "Update aixle-runner.")
      end

      def refuse(status, error, message)
        render json: { error: error, message: message }, status: status
      end

      def render_pair(pair, status: :ok, **extra)
        response.set_header("Cache-Control", "no-store")
        render json: extra.merge(
          access_token: pair.access_token, access_token_expires_at: pair.access_token_expires_at.iso8601,
          refresh_token: pair.refresh_token, refresh_token_expires_at: pair.refresh_token_expires_at.iso8601
        ), status: status
      end
    end
  end
end
