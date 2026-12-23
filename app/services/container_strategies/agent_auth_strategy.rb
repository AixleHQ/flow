# frozen_string_literal: true

module ContainerStrategies
  # AgentAuthStrategy
  # Strategy for agent authentication containers.
  #
  # Auth-specific:
  #   - before_cleanup: extracts auth files, saves AgentCredential
  #   - phase_config: exec awaits container_finished signal
  #
  class AgentAuthStrategy < AgentBaseStrategy
    DEFAULT_LOGIN_TTL = 1.hour.to_i

    # How long a login container may wait for the user to finish signing in. When it
    # runs out, the workflow moves on to cleanup and the pod is removed — this is what
    # reclaims a login the user walked away from (onboarding, profile).
    def self.login_ttl
      ttl = Settings.agents.login_ttl_seconds.to_i
      ttl.positive? ? ttl : DEFAULT_LOGIN_TTL
    end

    def phase_config(phase)
      case phase
      when :pull_image  then { timeout: 600 }
      when :exec        then { timeout: 300, await_signal: :container_finished, signal_timeout: self.class.login_ttl }
      when :cleanup     then { timeout: 120, always: true, retry: { max_attempts: 2, interval: 5 } }
      else                   { timeout: 300 }
      end
    end

    # == before_exec(container_id:, **) → {} ==
    # Seed the adapter's login setup files before the CLI launches.

    def before_exec(container_id:, **)
      container = resolve_container(container_id)

      # uid/gid must be the agent user, not root. A root-owned file under the agent's
      # HOME is readable but not writable, which breaks any login flow that needs to
      # create sibling state next to its config (e.g. `aws sso login` writing
      # ~/.aws/sso/cache/ next to a seeded ~/.aws/config).
      adapter.auth_setup_files.each do |path, content|
        wrote = runtime.write_file(container, path, content, **adapter.credential_write_options(path))
        if wrote == false
          Rails.logger.error("[AgentAuth] FAILED to write auth setup file: #{path}")
        else
          Rails.logger.info("[AgentAuth] Wrote auth setup file: #{path}")
        end
      end

      {}
    end

    # == exec ==
    # When the adapter provides launch commands, the entrypoint started `bash` (see
    # #ttyd_command) and we launch the CLI here — AFTER before_exec wrote the setup files.

    def exec(container_id:, **)
      result = super

      commands = adapter.auth_launch_commands
      send_tmux_sequence(resolve_container(container_id), commands) if commands.any?

      result
    end

    # == before_cleanup(container_id:, session_id:, **) → { auth_completed:, credential_id: } ==
    # Persists a credential ONLY when auth actually completed (a real token is
    # present). Cleanup runs unconditionally (always: true), and the agent's
    # config file may exist without a token — so gating on completion is what
    # prevents an empty/garbage credential from being created on a failed/aborted login.
    # A cancelled session saves nothing at all: cancelling is how the user throws a
    # login away (Sessions::Lifecycle.reset_auth), whatever it captured.

    def before_cleanup(container_id: nil, session_id: nil, error: nil, **)
      return {} if container_id.blank?

      session = session_id ? TerminalSession.find(session_id) : nil
      if session&.cancelled?
        Rails.logger.info("[AgentAuth] before_cleanup: session #{session.id} was cancelled — no credential saved")
        log_reaped(session, "cancelled")
        return { auth_completed: false }
      end

      container = resolve_container(container_id)
      agent_service = AgentCredentialsService.for(input[:agent_type])

      auth_files = extract_auth_files(container, agent_service)
      completed = auth_files.any? { |_p, content| content.present? && agent_service.adapter.auth_complete?(content) }
      result = { auth_completed: completed }

      if completed && session.present?
        credential = save_credentials(session, auth_files, agent_service)
        if credential
          result[:credential_id] = credential.id
          Rails.logger.info("[AgentAuth] Credential saved: #{credential.id}")
          # While this container is still up and signed in: the only chance to ask the
          # CLI about the account before the user's first session.
          persist_credential_metadata(container, credential, agent_service, :auth)
        end
      else
        Rails.logger.info("[AgentAuth] before_cleanup: auth not complete (#{auth_files.size} files) — no credential saved")
        log_reaped(session, error.present? ? "failed" : "abandoned") unless completed
      end

      result
    end

    protected

    def session_type = "auth_setup"

    def ttyd_command
      # If the adapter drives its own launch, start `bash`; otherwise the entrypoint
      # launches the agent's login command at container start.
      adapter.auth_launch_commands.any? ? "bash" : AUTH_COMMANDS.fetch(input[:agent_type])
    end

    private

    # One line per login pod torn down without a credential, so reaped logins can be
    # counted and aged from the logs (`[AgentAuth] login_pod_reaped`).
    def log_reaped(session, reason)
      return if session.nil?

      age = (Time.current - session.created_at).round
      Rails.logger.info(
        "[AgentAuth] login_pod_reaped session_id=#{session.id} agent_type=#{session.agent_type} " \
        "reason=#{reason} age_seconds=#{age} ttl_seconds=#{self.class.login_ttl}"
      )
    end

    def adapter
      @adapter ||= AgentCredentialsService.for(input[:agent_type]).adapter
    end

    def save_credentials(session, auth_files, agent_service)
      adapter = agent_service.adapter
      captured = build_credentials_from_files(auth_files, adapter)
      return nil if captured.blank?

      # Scoped by company because the write below is.
      current = SessionCompany.agent_credentials_for(session)
                              .find_by(agent_type: input[:agent_type])&.config_data
      config_data = adapter.reconcile_captured_credentials(current, captured)
      return nil if config_data.blank?

      # A login is a NEW authorization, so any default model chosen under the previous
      # one is dropped (a Bedrock inference-profile ARN cannot be invoked by a
      # subscription OAuth login, and every session would start on it).
      AgentCredential.from_artifacts(
        session.user_id,
        SessionCompany.company_id_for(session),
        input[:agent_type],
        config_data,
        new_authorization: true
      )
    end
  end
end
