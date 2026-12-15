# frozen_string_literal: true

module ContainerStrategies
  # AgentSessionStrategy
  # Strategy for agent session containers with pre-loaded credentials.
  #
  # Session-specific:
  #   - build_env_vars: credential/context env vars (the prompt goes in PROMPT_PATH)
  #   - before_exec: loads credentials via SessionContextService
  #   - exec: starts the agent in tmux and returns the terminal URLs (both modes)
  #   - before_cleanup: collects logs, outputs, usage
  #   - phase_config: non-interactive long timeout, interactive awaits signal
  #
  class AgentSessionStrategy < AgentBaseStrategy
    # Where a non_interactive session's prompt waits for the CLI, readable by the
    # agent's user only. An environment variable would be part of the pod spec, so
    # anyone who can read the Kubernetes API would see the whole task, and every
    # process in the container would inherit it — MCP servers, tools, whatever the
    # agent runs.
    PROMPT_PATH = "/tmp/.aixle-prompt"

    # The script an automatic session's agent pane runs instead of its shell (see
    # #launch_as_pane_process).
    LAUNCH_PATH = "/tmp/.aixle-launch"

    # Raised by an adapter's #credential_preflight when the credential written
    # to the container fails launch-time verification (see BaseAdapter).
    class ProvisioningError < StandardError
      attr_reader :code, :details

      def initialize(code, details, message: nil)
        @code = code
        @details = details
        super(message || "Credential preflight failed: #{code}")
      end
    end

    # A repository attached to the session did not clone. Without its checkout the
    # agent has no git credential helper either, so it would fail later on its own,
    # with the reason only in its log: the session stops here, git's error on it.
    class RepositoryCloneError < ProvisioningError
      def initialize(failed)
        summary = failed.map { |f| "#{Repository.display_name(f['full_name'])}: #{last_lines(f['error'])}" }.join("; ")
        super("repository_clone_failed", { repositories: failed }, message: "Repository did not clone. #{summary}")
      end

      private

      def last_lines(error)
        error.to_s.lines.map(&:strip).reject(&:empty?).last(2).join(" ")
      end
    end

    # A CLI whose prompt waits for its tools (BaseAdapter#prompt_waits_for_tools?) did not
    # list them in time. Given its prompt anyway, it would work without any of Flow's tools,
    # unable to report back, until the no-output check stopped it half an hour later.
    class ToolsNotConnectedError < ProvisioningError
      def initialize(seconds)
        super("agent_tools_not_connected", { waited_seconds: seconds },
              message: "The agent did not connect to Flow's tools within #{seconds} seconds, so it was not given its task.")
      end
    end

    # Pastes the prompt file into the agent pane and submits it. A bracketed paste keeps a
    # multi-line prompt one message, so it waits until the CLI's prompt box has turned
    # bracketed paste on (tmux's own record of the pane, `bracket_paste_flag`).
    PASTE_PROMPT_TEMPLATE = <<~'SH'
      ready() { [ "$(tmux display -p -t agent '#{bracket_paste_flag}')" = 1 ]; }
      for i in $(seq 1 60); do ready && break; sleep 0.5; done
      ready || exit 3
      tmux load-buffer -b aixle-prompt %<prompt>s \; paste-buffer -p -d -b aixle-prompt -t agent \; run-shell 'sleep 1' \; send-keys -t agent Enter
    SH

    # `exec` assembles the session before launching the agent — skills, repositories
    # and the BMAD install, which alone may take BmadMethodInjector::INSTALL_TIMEOUT
    # — so its budget has to cover all of them. An exec that outruns it cannot be
    # retried (SessionRuntimeOperation#replayable?): the session fails.
    #
    # `create_container` has 600 s because a runner pulls the image in it
    # (ContainerRuntime::RunnerRuntime, `container.start`); on hosted it is only
    # a larger timeout (DESIGN.md §12.3).
    SIGNAL_TIMEOUT = 82_800

    # `cleanup` may take a suspended session's checkpoint (Sessions::Checkpoint), whose
    # archive goes up from the container: its own budget, not the 120 s the logs need.
    def phase_config(phase)
      case phase
      when :pull_image  then { timeout: 600 }
      when :create_container then { timeout: 600 }
      when :exec        then { timeout: 600, await_signal: :container_finished, signal_timeout: SIGNAL_TIMEOUT }
      when :cleanup     then { timeout: cleanup_timeout, always: true, retry: { max_attempts: 2, interval: 5 } }
      else                   { timeout: 300 }
      end
    end

    def build_env_vars
      env_vars_list = super

      if input[:credential]&.metadata.present?
        agent_service = AgentCredentialsService.for(input[:agent_type])
        agent_service.adapter.env_vars_from_metadata(input[:credential].metadata)
          .each { |k, v| upsert_env_var(env_vars_list, k, v) }
      end

      # No config-item env injection here, deliberately: a session reaches its
      # attached config items through the `get_config_item` MCP tool and nowhere
      # else, so there is exactly one channel to reason about (and exactly one
      # that writes an audit row). See
      # docs/implementation-artifacts/spec-session-config-item-access.md.
      scrub_conflicting_auth_env(env_vars_list)
    end

    # Last step, after every other source has had its say: drop env the active provider
    # config would silently lose to. A leftover ANTHROPIC_API_KEY shadows a Bedrock
    # connection, and Claude Code hides Bedrock errors — so the symptom is an agent that
    # simply does not answer. The corporate runbook works around exactly this by
    # scrubbing stray keys before launch.
    def scrub_conflicting_auth_env(env_vars_list)
      credential = input[:credential]
      return env_vars_list if credential.nil?

      adapter = AgentCredentialsService.for(input[:agent_type]).adapter
      conflicting = adapter.conflicting_env_keys(credential.config_data)
      return env_vars_list if conflicting.empty?

      env_vars_list.reject do |entry|
        key = entry.to_s.split("=", 2).first
        conflicting.include?(key).tap do |dropped|
          Rails.logger.info("[AgentSession] dropped #{key}: conflicts with the active provider") if dropped
        end
      end
    end

    def build_labels
      super.merge("aixle.session_type" => "agent_session")
    end

    # == before_exec(container_id:, **) → {} ==

    def before_exec(container_id:, **)
      container = resolve_container(container_id)
      cid = runtime.container_identifier(container)
      raise "Container not ready for before_exec" if cid.blank?

      session = TerminalSession.find(input[:session_id])
      adapter = AgentCredentialsService.for(input[:agent_type]).adapter
      credential = input[:credential]

      first_login = credential.nil? && session.mode == "interactive" && session.agent_session?
      if credential.nil? && AgentCredentialsService.supported?(input[:agent_type]) && !first_login
        raise_unresolved_credential!(session)
      end

      # Read before anything reaches the container: an unreadable login stops here.
      credential&.config_data
      refresh_expiring_credential!(credential, session)
      adapter.repair_credential!(credential) if credential
      initial_write_error = nil
      begin
        SessionContextService.assemble_session_context(container, session, credential: credential)
      rescue AgentCredentialsService::CredentialWriteError => e
        initial_write_error = e
      end
      run_credential_preflight!(adapter, container, cid, initial_write_error: initial_write_error) if credential.present?
      failed_repos = Array(session.reload.metadata&.dig("failed_repos"))
      raise RepositoryCloneError.new(failed_repos) if failed_repos.any?
      if session.restored_from_session_id
        Sessions::Restore.new(session: session, container: container, runtime: runtime, adapter: adapter).call
      end
      {}
    rescue Encryptable::DecryptionError => e
      # The agent's own login is unreadable: signing in again stores a readable one.
      # Anything else unreadable (an MCP server's values, a config item) fails as is.
      raise unless credential && e.model == "AgentCredential" && e.record_id == credential.id

      Rails.logger.error("[AgentSession] #{e.message}")
      raise AgentCredential::PreflightError.new(credential, reason: :unreadable)
    end

    # == exec(container_id:, **) → { websocket_url:, ... } ==

    def exec(container_id:, **)
      container = resolve_container(container_id)
      launch_agent_in_tmux(container)

      result = super(container_id: container_id)
      result.delete(:watcher_url)
      result
    end

    # == before_cleanup(container_id:, **) → { logs_count:, outputs_count: } ==

    # `suspend:` is the cleanup activity's decision (Sessions::Suspension.due?). A suspended
    # session keeps its outputs in the checkpoint instead of turning them into assets; if
    # the checkpoint cannot be taken it ends like any other session.
    def before_cleanup(container_id: nil, suspend: false, **)
      return {} if container_id.blank?

      container = resolve_container(container_id)
      session = TerminalSession.find(input[:session_id])
      agent_service = AgentCredentialsService.for(input[:agent_type])

      flush_agent_telemetry(container, session, agent_service.adapter)
      export_chat(container, session, agent_service.adapter)
      logs_count, log_contents = collect_logs(container, session, agent_service)
      Insights::Relay.capture_logs(session, log_contents, agent_service.adapter)
      terminal = collect_terminal_output(container, session)
      checkpoint = suspend && take_checkpoint(container, session, agent_service.adapter)
      outputs = checkpoint ? Collection.none : collect_outputs(container, session)
      logs_count += terminal.count
      outputs_count = outputs.count
      report_uncollected_whole(session, terminal.uncollected + outputs.uncollected)
      # Refresh first: an agent that rotates its token during a session leaves the
      # stored credential stale, and usage collection may need to call the vendor with
      # it (Kiro reads its credit counter, Grok prices models from the catalogue).
      # Collecting first would spend the run's last API call on an expired token.
      persist_refreshed_credentials(container, session, agent_service)
      persist_credential_metadata(container, SessionCompany.agent_credentials_for(session).find_by(agent_type: input[:agent_type]), agent_service, :session)
      record_conversation_ids(container, session, agent_service.adapter)
      collect_usage(session, agent_service, log_contents)
      IntegrationCleanupService.release_session_locks!(session)

      Rails.logger.info("[AgentSession] Cleanup: #{logs_count} logs, #{outputs_count} outputs")
      { logs_count: logs_count, outputs_count: outputs_count }
    end

    # At most this many lines of the cleanup's uncollected-files report are written.
    MAX_UNCOLLECTED_NOTES = 50

    # Seconds the cleanup waits for a stopped CLI to export what it holds and exit.
    FLUSH_TIMEOUT = 5

    CONVERSATION_ID = /\A[\w-]{1,128}\z/
    MAX_CONVERSATION_IDS = 500

    protected

    def session_type = "agent_session"

    def cleanup_timeout = Sessions::Checkpoint::CLEANUP_TIMEOUT

    def take_checkpoint(container, session, adapter)
      Sessions::Checkpoint.new(session: session, container: container, runtime: runtime, adapter: adapter).call
    rescue StandardError => e
      Rails.logger.error("[AgentSession] session=#{session.id} checkpoint failed: #{e.class}: #{e.message}")
      session.update_columns(metadata: session.metadata.to_h.merge(Sessions::Suspension::ERROR_KEY => e.message.truncate(500)))
      nil
    end

    def ttyd_command
      "bash"
    end

    def services_ports
      [ 7681, 8443 ]
    end

    def resolve_model(session)
      return session.requested_model if session.requested_model.present?

      # Fall back to the default model chosen on THIS session's company credential. The
      # pin is per credential, and a credential is per company — a model pinned against
      # another company's Bedrock account does not exist here.
      credential = SessionCompany.agent_credentials_for(session).find_by(agent_type: session.agent_type)
      credential&.default_model
    end

    private

    def raise_unresolved_credential!(session)
      step_run = session.step_run
      details = {
        session_id: session.id,
        step_run_id: step_run&.id,
        workflow_run_id: step_run&.workflow_run_id,
        session_type: session.session_type,
        mode: session.mode,
        session_agent_type: session.agent_type,
        input_agent_type: input[:agent_type],
        user_id: session.user_id,
        session_company_id: session.company_id,
        project_id: session.project_id,
        project_company_id: session.project&.company_id,
        effective_company_id: SessionCompany.company_id_for(session),
        credential_candidates: AgentCredential.where(user_id: session.user_id).pluck(:id, :company_id, :agency_id, :agent_type)
      }

      raise ProvisioningError.new("credential_not_resolved", details)
    end

    # Give the container a token that outlives the session it is about to run. The
    # 5-minute sweep only refreshes a token in the last stretch of its life, so a
    # session starting just before that window would otherwise carry a token with
    # minutes left and die halfway through on an opaque 401.
    #
    # A refresh that fails without condemning the credential is not fatal here: the
    # token in hand is still valid, and the session is better off starting with it
    # than not starting at all. A rejected BASE login is fatal — nothing in the
    # container can recover from it, so say so now with the message that names the fix.
    def refresh_expiring_credential!(credential, session)
      return if credential.nil?

      result = AgentCredential.rotating_for_session(session.id) do
        credential.refresh_if_expiring!(excluding_session_id: session.id)
      end

      # Deferring to the container that holds these tokens means this session starts
      # on whatever is stored, which may be little. Say so: the alternative is finding
      # out from a 401 halfway through a session and having nothing to correlate it to.
      if result == :held
        # Deferring is only tolerable while the token is alive. Once the base login has
        # expired, the copy we would write into this container is dead and nothing inside
        # it can renew: the container would print "Login expired" and sit there until the
        # no-output watchdog reaped it half an hour later. Say it now, with the CTA.
        raise AgentCredential::PreflightError, credential if credential.base_login_expired?

        left = credential.expires_at ? ((credential.expires_at - Time.current) / 60).round : nil
        Rails.logger.warn("[AgentSession] Starting session #{session.id} on credential #{credential.id} " \
                          "with #{left || '?'}m of token life: another live session holds these tokens, " \
                          "so refreshing now would invalidate the copy it is running on")
        return
      end

      return unless result.is_a?(Hash) && result[:status] == :error

      # AgentCredential#renew! has already recorded the failure, and reported it if it may be ours.
      raise AgentCredential::PreflightError, credential if AgentCredential.permanent_failure?(result)

      Rails.logger.warn("[AgentSession] Pre-launch token refresh failed for credential " \
                        "#{credential.id}: #{result[:detail]} — starting on the token in hand")
    end

    # Adapter hook for launch-time credential verification (e.g. Codex's
    # auth.json stat before tmux launch — see BaseAdapter#credential_preflight).
    # Most agents have nothing to check here, so #credential_preflight returns
    # nil and this is a no-op — the strategy never needs to know which agent
    # type, if any, requires the check.
    #
    # Exactly one attempt: a masking retry would hide a real seed/entrypoint
    # race instead of surfacing it (review decision on PR #252) — the
    # diagnostic details on ProvisioningError are what make that race
    # debuggable, not a retry loop.
    def run_credential_preflight!(adapter, container, container_id, initial_write_error: nil)
      if initial_write_error
        details = initial_write_error.details.merge(attempt: 1, attempts: 1)
        Rails.logger.warn("[AgentSession] Credential write failed: #{details.inspect}")
        raise ProvisioningError.new("auth_file_write_failed", details)
      end

      result = adapter.credential_preflight(runtime, container, container_id)
      return if result.nil? || result[:valid]

      details = result.except(:valid, :error_code).merge(
        write_outcome: "initial_write_verified", attempt: 1, attempts: 1
      )
      Rails.logger.warn("[AgentSession] Credential preflight failed: #{details.merge(error_code: result[:error_code]).inspect}")
      raise ProvisioningError.new(result[:error_code], details)
    end

    # An interactive session's CLI is typed into the pane's shell, which its person can
    # start it again from; `clear` keeps the typed launch line off their screen. An
    # automatic session's CLI becomes the pane's own process instead, so that its exit
    # is tmux's to report (Sessions::Checks::AgentExited).
    def launch_agent_in_tmux(container)
      session = TerminalSession.find(input[:session_id])
      adapter = AgentCredentialsService.for(input[:agent_type]).adapter
      prompted = starts_on_prompt?(session)
      pasted = prompted && adapter.prompt_waits_for_tools?
      write_prompt!(container, agent_prompt(session), adapter.container_uid) if prompted
      Sessions::ToolsListed.forget!(session) if pasted
      cmd = agent_command(container, session, adapter, prompt_path: (PROMPT_PATH if prompted && !pasted))

      if session.mode == "non_interactive"
        launch_as_pane_process(container, session, cmd, adapter.container_uid)
      else
        send_tmux_command(container, "clear; #{cmd}")
      end
      Rails.logger.info("[AgentSession] Launched agent in tmux: #{cmd}")
      submit_prompt_once_tools_listed!(container, session) if pasted
    end

    # A chat-interface session runs the bridge, which starts the CLI over its protocol and
    # sends the prompt as the first message; any other runs the CLI's TUI with the prompt
    # as its argument.
    def agent_command(container, session, adapter, prompt_path:)
      model = resolve_model(session)
      if session.chat_interface?
        write_bridge!(container, adapter)
        return Sessions::Chat::Bridge.launch_command(adapter, mode: session.mode, model: model, effort: session.reasoning_effort,
                                                     prompt_path: prompt_path, resume_id: Sessions::Restore.resume_id(session))
      end

      cmd = Sessions::Restore.launch_command(session, adapter, mode: session.mode, model: model, effort: session.reasoning_effort)
      prompt_path ? "#{cmd} #{adapter.prompt_argument("\"$(cat #{prompt_path})\"")}" : cmd
    end

    def write_bridge!(container, adapter)
      uid = adapter.container_uid
      return if runtime.write_file(container, Sessions::Chat::Bridge::SCRIPT_PATH, Sessions::Chat::Bridge::SCRIPT,
                                   mode: 0o644, uid: uid, gid: uid)

      raise "Could not write the chat bridge into the container"
    end

    def submit_prompt_once_tools_listed!(container, session)
      seconds = Settings.agents.mcp.startup_timeout_ms / 1000
      raise ToolsNotConnectedError.new(seconds) unless Sessions::ToolsListed.wait(session, timeout: seconds)

      paste = format(PASTE_PROMPT_TEMPLATE, prompt: runtime.exec_path(session, PROMPT_PATH))
      _stdout, stderr, status = runtime.exec(container, [ "sh", "-c", paste ], stdout: true, stderr: true)
      raise "Could not give the agent its prompt: #{Array(stderr).join.strip.presence || "exit #{status}"}" unless status.to_i.zero?

      Rails.logger.info("[AgentSession] session=#{session.id} prompt pasted once the agent listed its tools")
    end

    # An interactive workflow step carries its instructions as initial_prompt too, but its
    # person starts the work: the agent reads them from the context file
    # (ContextBuilders::WorkflowContext#instructions_are_the_prompt?). The builder's prompt
    # is an opener that has the agent greet its person and ask what to automate.
    def starts_on_prompt?(session)
      session.initial_prompt.present? && (session.mode == "non_interactive" || session.aixle_builder?)
    end

    # The pane's shell is replaced by the CLI (`respawn-pane -k`), and the pane is kept
    # once the CLI exits (`remain-on-exit`), with what it printed and its exit status. The
    # CLI starts from an interactive bash that execs into the launch script, so it gets
    # the environment a command typed into the pane would, ~/.bashrc included (Cursor CLI
    # is on the PATH only through it). The pane's pipe to /tmp/terminal_output.log
    # survives the respawn. The runtime says which shell starts the process
    # (ContainerRuntime::BaseRuntime#pane_shell).
    def launch_as_pane_process(container, session, cmd, uid)
      unless runtime.write_file(container, LAUNCH_PATH, "#{cmd}\n", mode: 0o700, uid: uid, gid: uid)
        raise "Could not write the session's launch script into the container"
      end

      shell = runtime.pane_shell(session)
      script = "for i in $(seq 1 30); do tmux has-session -t agent 2>/dev/null && break; sleep 0.2; done; " \
               "tmux set-option -w -t agent remain-on-exit on \\; " \
               "respawn-pane -k -t agent #{Shellwords.shellescape("#{shell} -ic 'exec bash #{LAUNCH_PATH}'")}"
      runtime.exec(container, [ "sh", "-c", script ])
    end

    def agent_prompt(session)
      session.initial_prompt
    end

    def write_prompt!(container, prompt, uid)
      return if runtime.write_file(container, PROMPT_PATH, prompt.to_s, mode: 0o600, uid: uid, gid: uid)

      raise "Could not write the session's prompt into the container"
    end

    # Built once per cleanup: resolving the session's attached secrets decrypts
    # rows, and both collectors run back to back over the same session.
    def secret_redactor(session)
      @secret_redactor ||= Sessions::SecretRedactor.for_session(session)
    end

    # → ContainerStrategies::Collection
    def collect_terminal_output(container, session)
      # The file is populated live by the `agent` pane's tmux pipe-pane, set up in
      # docker/base/entrypoint.sh at container start (`tee -a /tmp/terminal_output.log`),
      # so it already holds the raw ANSI stream — no capture-pane snapshot needed.
      read = read_file_result_or_nil(container, "/tmp/terminal_output.log")
      uncollected = uncollected_note("/tmp/terminal_output.log", read)
      content = read&.content
      content = container_stdout(container) if content.nil?
      return Collection.of(0, uncollected) if content.blank?

      # Anything the agent echoed — a value it read through get_config_item, most
      # of all — is in this stream, often split by the TUI's colour codes and line
      # wraps. The container's pane filter masked it as it was written; this pass
      # sees the whole file at once, which no streaming filter can.
      content = secret_redactor(session).terminal(content)

      io = StringIO.new(content)
      io.define_singleton_method(:original_filename) { "terminal_output.log" }

      SessionLog.create!(
        terminal_session: session,
        name: "terminal_output.log",
        file: io,
        file_size: content.bytesize,
        content_type: "text/plain; charset=utf-8"
      )
      Collection.of(1, uncollected)
    rescue StandardError => e
      Rails.logger.warn("[AgentSession] Failed to collect terminal output: #{e.message}")
      Collection.none
    end

    # A container that was killed (out of memory, evicted) cannot be exec'd into, so
    # its file is out of reach — but the same tee writes the pane to the container's
    # stdout, which the runtime keeps until the pod or container is removed, and
    # cleanup only removes it after this collection.
    def container_stdout(container)
      runtime.container_logs(container)[:stdout].presence
    rescue StandardError => e
      Rails.logger.warn("[AgentSession] Failed to read container stdout: #{e.message}")
      nil
    end

    def collect_logs(container, session, agent_service)
      return [ 0, {} ] unless agent_service.adapter.respond_to?(:session_log_paths)

      result = Sessions::LogCollector.new(
        session: session,
        container: container,
        adapter: agent_service.adapter,
        runtime: runtime,
        redactor: secret_redactor(session)
      ).call

      if result.failures.any?
        Rails.logger.warn("[AgentSession] session=#{session.id} incomplete log collection: #{result.failures.join('; ')}")
      end

      [ result.count, result.contents ]
    rescue StandardError => e
      Rails.logger.error("[AgentSession] session=#{session.id} log collection failed: #{e.class}: #{e.message}")
      [ 0, {} ]
    end

    # → ContainerStrategies::Collection
    def collect_outputs(container, session)
      output_dir = Asset::OUTPUT_DIR

      # Recurse: agents organize outputs into subdirs (e.g. outputs/presentation/index.html).
      # A -maxdepth 1 scan would silently miss all of them. The relative path (not the bare
      # basename) becomes the asset name so nested files keep their structure and distinct
      # files that share a basename across subdirs don't collide on the name uniqueness index.
      result = runtime.exec(
        container,
        [ "/bin/sh", "-c", "find #{output_dir} -type f 2>/dev/null || true" ],
        stdout: true, stderr: true
      )
      return Collection.none unless result[2].zero?

      files = result[0].join.split("\n").reject(&:blank?)
      return Collection.none if files.empty?

      resolve_output_scope(session)
      count = 0
      uncollected = []

      files.each do |file_path|
        relative = file_path.sub("#{output_dir}/", "")
        filename = File.basename(relative)
        read = read_file_result_or_nil(container, file_path)
        uncollected.concat(uncollected_note(file_path, read))
        content = read&.content
        if content.blank?
          # A dropped output used to leave no trace at all — the asset simply never
          # appeared. Log it, so an unreadable file is distinguishable from an empty one.
          Rails.logger.warn("[AgentSession] Skipped output #{file_path}: #{content.nil? ? 'unreadable' : 'empty'}")
          next
        end

        tmpfile = Tempfile.new([ "output-", File.extname(filename) ])
        tmpfile.binmode
        tmpfile.write(content)
        tmpfile.rewind

        Sessions::OutputAssets.create!(session, relative, tmpfile)
        count += 1
      rescue StandardError => e
        Rails.logger.warn("[AgentSession] Failed to collect output #{file_path}: #{e.message}")
      ensure
        tmpfile&.close!
      end

      Collection.of(count, uncollected)
    rescue StandardError => e
      Rails.logger.warn("[AgentSession] Failed to list outputs: #{e.message}")
      Collection.none
    end

    def resolve_output_scope(session) = Sessions::OutputAssets.scope_for(session)

    # What the cleanup's own reads could not collect whole (a runner session's
    # file or output over 1 MiB, where the platform's storage cannot sign an
    # upload) goes into the cleanup's `log-collection-report.txt`, next to what
    # the log collector reported, so that a cut log is not taken for a whole one.
    def report_uncollected_whole(session, notes)
      return if notes.empty?

      lines = notes.first(MAX_UNCOLLECTED_NOTES).map { |note| "- #{note}\n" }
      lines << "- … and #{notes.size - MAX_UNCOLLECTED_NOTES} more\n" if notes.size > MAX_UNCOLLECTED_NOTES
      text = "Session #{session.id} — files and outputs not collected whole:\n\n#{lines.join}"
      report = SessionLog.find_by(terminal_session: session, name: Sessions::LogCollector::REPORT_NAME)
      text = "#{report.file.read}\n#{text}" if report

      io = StringIO.new(text)
      io.define_singleton_method(:original_filename) { Sessions::LogCollector::REPORT_NAME }
      attributes = { file: io, file_size: text.bytesize, content_type: "text/plain; charset=utf-8" }
      if report
        report.update!(attributes)
      else
        SessionLog.create!(attributes.merge(terminal_session: session, name: Sessions::LogCollector::REPORT_NAME))
      end
    rescue StandardError => e
      Rails.logger.warn("[AgentSession] Failed to report the files not collected whole: #{e.message}")
    end

    # Stops a CLI that exports its telemetry only at a turn's end or on shutdown
    # (Agents::BaseAdapter#telemetry_flush_process), so the session's last turn reaches the
    # collector, and Insights, before the logs are read. Not while the session is running or
    # ready: Sessions::Checks::AgentExited fails a step whose CLI exits, and a suspended
    # session's checkpoint is taken from a ready one.
    def flush_agent_telemetry(container, session, adapter)
      pattern = adapter.telemetry_flush_process
      return if pattern.blank? || session.reload.container_up?

      # A chat's bridge goes with its CLI: it waits for the CLI to exit, and a CLI stopped
      # under a bridge still running would be told in the chat as having stopped on its own.
      pattern = "#{pattern}|#{Sessions::Chat::Bridge::PROCESS}" if session.chat_interface?
      quoted = Shellwords.shellescape(pattern)
      runtime.exec(container, [ "sh", "-c", "pkill -TERM -f #{quoted} || exit 0; for i in $(seq 1 #{FLUSH_TIMEOUT * 10}); " \
                                            "do pgrep -f #{quoted} >/dev/null || exit 0; sleep 0.1; done" ])
    rescue StandardError => e
      Rails.logger.warn("[AgentSession] session=#{session.id} could not stop the CLI for its telemetry: #{e.message}")
    end

    def export_chat(container, session, adapter)
      command = adapter.chat_export_command
      return if command.blank?

      _stdout, stderr, status = runtime.exec(container, [ "sh", "-c", command ], stdout: true, stderr: true, timeout: 30)
      return if status.to_i.zero?

      Rails.logger.warn("[AgentSession] session=#{session.id} could not export the agent's chat: " \
                        "#{Array(stderr).join.strip.presence || "exit #{status}"}")
    rescue StandardError => e
      Rails.logger.warn("[AgentSession] session=#{session.id} could not export the agent's chat: #{e.message}")
    end

    def record_conversation_ids(container, session, adapter)
      command = adapter.conversation_ids_command
      return if command.blank?

      stdout, _stderr, status = runtime.exec(
        container, [ "sh", "-c", "cd #{Shellwords.shellescape(adapter.home_dir)} && #{command}" ], stdout: true, stderr: true
      )
      return unless status.to_i.zero?

      ids = stdout.join.split.grep(CONVERSATION_ID).uniq.first(MAX_CONVERSATION_IDS)
      session.merge_jsonb!(:metadata, "conversation_ids" => ids)
    rescue StandardError => e
      Rails.logger.warn("[AgentSession] session=#{session.id} could not list the agent's conversations: #{e.message}")
    end

    def collect_usage(session, agent_service, log_contents = {})
      return unless agent_service.adapter.respond_to?(:collect_usage)
      agent_service.adapter.collect_usage(session, log_contents)
    rescue StandardError => e
      Rails.logger.error("[AgentSession] Failed to collect usage: #{e.message}")
    end

    # Agents (e.g. Claude Code) refresh their access/refresh tokens during a
    # session. Those refreshed tokens live only in the container's config files;
    # without this, the next session reloads the old (possibly expired) token.
    def persist_refreshed_credentials(container, session, agent_service)
      auth_files = extract_auth_files(container, agent_service)
      return unless auth_files_complete?(auth_files, agent_service)

      config_data = build_credentials_from_files(auth_files, agent_service.adapter)
      return if config_data.blank?

      # This session's company's credential — the same row the write below targets.
      credential = SessionCompany.agent_credentials_for(session).find_by(agent_type: input[:agent_type])
      return unless credential
      return if credential.config_data == config_data # cheap pre-check, avoids locking on no-op

      adapter = agent_service.adapter
      # Lock the row so concurrent sessions can't race the read-merge-write. The adapter
      # merges per token block and refuses to downgrade a newer stored token to an older
      # one — refresh-token rotation means a late-cleaning session could otherwise persist
      # an already-revoked token or wipe a token block (e.g. designOauth) it never touched.
      credential.with_lock do
        current = credential.config_data
        # Read out of the container, so rotations only (BaseAdapter#merge_container_credentials).
        merged = adapter.merge_container_credentials(current, credential.without_retired_grants(config_data),
                                                credential_id: credential.id)
        next if merged == current

        AgentCredential.from_artifacts(session.user_id, SessionCompany.company_id_for(session), input[:agent_type], merged)
        Rails.logger.info("[AgentSession] Persisted refreshed #{input[:agent_type]} credentials for user #{session.user_id}")
      end
    rescue StandardError => e
      Rails.logger.warn("[AgentSession] Failed to persist refreshed credentials: #{e.message}")
    end
  end
end
