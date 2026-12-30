# frozen_string_literal: true

require "base64"
require "json"
require "net/http"
require "shellwords"
require "sqlite3"
require "tempfile"

module Agents
  # AWS Kiro CLI adapter (binary `kiro-cli`, installed from https://cli.kiro.dev/install).
  #
  # Config layout inside the container:
  #   ~/.local/share/kiro-cli/data.sqlite3 — the CLI's own state store, and the ONLY
  #                         place a login is kept. It is a SQLite database, not JSON.
  #   ~/.kiro/settings/mcp.json — MCP servers (shared with Kiro IDE; user scope).
  #   ~/.kiro/steering/*.md — always-loaded project/user standards. On the CLI the
  #                         `inclusion:` frontmatter modes are ignored and everything
  #                         in the directory is loaded, which is what makes this the
  #                         right home for the Aixle session context.
  #   ~/.kiro/skills/     — where `skills add -g -a kiro-cli` installs skills
  #                         (Kiro implements the open Agent Skills standard).
  #
  # Auth: the auth container runs the device-code login (AgentBaseStrategy::AUTH_COMMANDS).
  # Kiro's default login opens a browser, which cannot work here — the CLI says so
  # itself and points at `--use-device-flow`, which prints a URL and a one-time code
  # the user completes on their own device.
  #
  # Because the login lands in a SQLite database rather than a JSON document, two
  # things differ from every other runtime here:
  #
  #   * The watcher cannot decide completion by a key lookup, and cannot use the file's
  #     existence either: the database is created the moment the CLI first runs, and a
  #     device-registration row lands as soon as the code is displayed. What appears
  #     only on success is the token payload and the selected profile, so completion
  #     is a byte-marker test on the file (AUTH_MARKERS, and `__contains__:` in the
  #     watcher).
  #   * The credential is an opaque base64 blob of the database, written back byte for
  #     byte. It is read only to lift the bearer and profile ARN out (#auth_record) —
  #     never rewritten. Nothing is keyed on the token ROW's name: that name is derived
  #     from the login method the user picked, and an earlier version that gated on one
  #     discarded real logins, leaving a runtime that looked configured while every
  #     session started signed out.
  #
  # Billing note: Kiro meters in credits, not tokens, so a session's cost is its credits
  # at Settings.agents.kiro.credit_usd — what a credit's worth of work costs at the
  # models' public API prices, as most other runtimes report cost (Cursor reports what
  # Cursor bills) — and token counts stay zero. Sources, best first, because each covers
  # a case the next one down does not:
  #
  #   1. The CLI's OpenTelemetry export (#ingest_usage). Its endpoint is configurable,
  #      so the platform points it at the same collector Claude Code reports into, and
  #      `kiro_cli_credits_consumed` arrives per turn with the model attached. Exact and
  #      attributable to this session.
  #   2. What the CLI recorded the session cost, read at cleanup (#collect_usage): the
  #      running total in its transcript, else the credits on each model response or
  #      the `usageSummary` activities in the MITM log.
  #   3. The movement of the ACCOUNT's credit counter across the session. Coarse: every
  #      session on the account, and the user's own Kiro IDE, lands in the same number.
  #      Last resort, and the reason a baseline is seeded at login.
  class KiroCliAdapter < BaseAdapter
    # Where the CLI keeps its login. The stored blob is written straight here for a new
    # session: every process in an agent container runs as root, so a file the platform
    # writes is one the CLI can also open read-write — no staging copy, and therefore
    # no shell prefix on the launch command.
    STATE_PATH = ".local/share/kiro-cli/data.sqlite3"

    # Startup questions the CLI would otherwise ask, pre-answered. Keys and their
    # meanings are the CLI's own (`kiro-cli settings list --all`); the file is where it
    # records the answers itself, verified by watching it change after answering the
    # trust prompt by hand.
    #
    #   * the trust-all gate is a blocking confirmation on every `chat --trust-all-tools`
    #     startup. In an interactive terminal it is one keypress; in a non_interactive
    #     workflow step nobody can answer it and the session sits at `ready` forever —
    #     the failure Codex's trust dialog already caused once (task #605).
    #   * auto-update would pull a different CLI than the image pins, and the change is
    #     thrown away with the container anyway.
    #   * since 2.37 the CLI upgrades a V2-format agent config it finds in the repo's own
    #     `.kiro/agents/` in place and leaves a `.json.bak` beside it — changes to the
    #     user's working tree an agent could commit. Off, it prints a one-line notice.
    #   * since 2.35 every session pane opens with a three-line "running as root" warning;
    #     every process here runs as root on purpose (see STATE_PATH).
    #
    # `telemetry.enabled` is deliberately NOT set here, and neither is
    # `KIRO_DISABLE_TELEMETRY`. Both were, until measuring what they do: the CLI's
    # telemetry is its OpenTelemetry export, and turning it off takes
    # `kiro_cli_credits_consumed` with it — a container with the setting false sent
    # nothing but `kiro_cli_daily_heartbeat`, and the env var stopped the export
    # entirely. Silencing it is not a privacy win either, because what the export goes
    # to is configurable: #default_env_vars points it at the platform's own collector
    # (its default target is Kiro's `telemetry.desktop.kiro.dev`), so the traffic is
    # redirected rather than duplicated.
    CLI_SETTINGS = {
      "chat.disableTrustAllConfirmation" => true,
      "app.disableAutoupdates" => true,
      "chat.enableAutoAgentUpgrade" => false,
      "app.warnOnElevatedPrivileges" => false,
      # Off by default in 3.0.0, pinned so a flipped default cannot move the chat onto
      # the alternate screen, where the tmux scrollback and the stored log replay would
      # hold a single frame (Codex flipped its own in 0.157).
      "chat.startFullscreen" => false,
      # Code-to-Spec analysis (`c2s_*` tools plus local code indexing) was opt-in in 3.0.0;
      # from 3.5.0 it is on unless set to false wherever Kiro's server-side rollout reaches
      # the account, which would change automatic runs without a changelog entry.
      "chat.enableC2s" => false,
      # On in 3.14.0: a command that runs longer than 60 seconds moves to the background and
      # the turn may end while it runs. In an automatic session that reads as an agent that
      # stopped without finish_session (Sessions::Checks::TurnEnd).
      "chat.enableAutoBackground" => false
    }.freeze

    # Kiro's current engine, the default since CLI 3.0. The flag still outranks a saved
    # `chat.agentEngine` and skips 3.0's first-launch "Continue with V3 / Stay on V2" choice.
    V3_FLAG = "--v3"

    # V3 replaced the trust flags with a permissions policy whose default is to ask
    # before anything not explicitly allowed — which nobody can answer in a
    # non_interactive workflow step. `--trust-all-tools` still works as a session-scope
    # override ("continues to function for CI use cases", per the V3 permissions docs),
    # but this policy file is the native expression of "the container IS the sandbox"
    # and does not depend on a compatibility flag outliving the transition.
    PERMISSIONS_POLICY = { "rules" => [ { "capability" => "all", "effect" => "allow" } ] }.freeze

    # The 16-byte header every SQLite database starts with, NUL included. Written as an
    # escape rather than a literal NUL so this file stays text.
    SQLITE_MAGIC = "SQLite format 3\u0000"

    # Far above any login database the CLI writes; a blob this large is refused unread.
    MAX_STATE_BYTES = 32 * 1024 * 1024

    # A state database this process will not open or write.
    class UntrustedState < SQLite3::Exception; end

    # Kiro's control plane, read off the CLI's own traffic through the MITM proxy: a
    # private AWS-JSON 1.0 service, operation in X-Amz-Target, bearer token. Undocumented
    # and not anonymous.
    #
    # This is the V3 service, NOT the CodeWhisperer host the CLI used before it
    # (`codewhisperer.<region>.amazonaws.com`, `AmazonCodeWhispererService.*`). That one
    # still answers GetUsageLimits, but ListAvailableModels on it now returns 403
    # "Your subscription does not support this application" for every `origin` value —
    # the operation moved, the header did not.
    API_HOST_TEMPLATE = "https://management.%<region>s.kiro.dev/"
    API_CONTENT_TYPE = "application/x-amz-json-1.0"
    LIST_MODELS_TARGET = "KiroControlPlaneBearerService.ListAvailableModels"
    USAGE_LIMITS_TARGET = "KiroControlPlaneBearerService.GetUsageLimits"
    LIST_PROFILES_TARGET = "KiroControlPlaneBearerService.ListAvailableProfiles"

    # Both operations reject a bare {} body: they want the calling surface and the
    # profile the token is scoped to. `AI_EDITOR` is what the CLI itself sends.
    API_ORIGIN = "AI_EDITOR"

    # Region when the profile ARN carries none. The CLI's own endpoints are pinned to
    # us-east-1, so that is the safer default than guessing from anything else.
    DEFAULT_REGION = "us-east-1"

    # Kiro meters in credits. GetUsageLimits reports the account's credit balance in
    # `usageBreakdownList`, which is what the account-counter fallback takes its delta of.
    CREDIT_RESOURCE_TYPE = "CREDIT"

    # The account's credit counter as of the last session that finished, kept on the
    # credential so the next session can price itself as the movement since then.
    LAST_CREDITS_KEY = "kiro_last_credits"

    # The model catalogue as the CLI reported it, kept on the credential's metadata.
    MODELS_METADATA_KEY = "kiro_models"

    # Where the MITM proxy's capture lands in the artifacts hash #collect_usage is given
    # (see #session_log_paths), and the activity the CLI posts there once per prompt
    # turn with what that turn cost.
    MITM_LOG_KEY = "logs/http.log"
    USAGE_SUMMARY_ACTIVITY = "usageSummary"
    RESPONSE_CREDITS_KEY = "kiro:credits"

    # A Kiro session's transcript as #session_log_name stores it, and the metadata entry
    # in it that carries the session's running cost.
    TRANSCRIPT_LOG = %r{\Alogs/(sess_[^/]+)\.messages\.jsonl\z}
    CREDIT_SPLIT_KEY = "creditSplit"
    TRANSCRIPT_SOURCE = "transcript_credit_split"
    # Each assistant entry of a transcript names its model as `qdev::<model id>`.
    TRANSCRIPT_MODEL_KEY = "reasoningModelId"

    # The model Kiro runs its auxiliary calls on (`callPath: auxiliary` in its server
    # log): a session's title, a summary. Never the model the session itself ran on.
    AUXILIARY_MODEL = "simple-task"

    # Kiro's V3 agent only accepts a plain-HTTP MCP server on a loopback host, so the
    # container forwards one to the platform's internal MCP service. The port is
    # arbitrary but fixed: it is written into mcp.json and opened by the watcher.
    MCP_FORWARD_PORT = 4002
    # The same for the MCP proxy, through which the session's remote MCP servers are
    # reached (docs/design/mcp-step-tool-allowlist.md §4.2).
    MCP_PROXY_FORWARD_PORT = 4012
    LOOPBACK_HOST = "localhost"
    LOOPBACK_HOSTS = %w[localhost 127.0.0.1 ::1].freeze

    # The CLI's own OpenTelemetry counter for what a turn cost, in credits. Exported
    # with DELTA temporality, so batches add up rather than replacing one another —
    # which is exactly what UsageStatistics::Accumulator does with them. Carries `model`
    # and `session_id` as data-point attributes.
    CREDITS_METRIC = "kiro_cli_credits_consumed"
    OTEL_EXPORT_INTERVAL_MS = "2000"

    # Marks a usage row as already priced from the telemetry stream, so cleanup's
    # coarser fallbacks know to leave it alone.
    OTEL_EVENT_SOURCE = "otlp_credits_consumed"

    # The `state` row holding the CodeWhisperer profile the CLI selected at the end of
    # the login. Its ARN is required on every API call and carries the region they go
    # to, which is NOT the identity-centre region also stored there (`auth.idc.region`
    # was us-west-2 on an account whose profile lives in us-east-1).
    #
    # An IAM Identity Center login writes it only after the user picks a profile, which
    # comes after the token. Two production IdC credentials captured before that step
    # carried no such row while their tokens were live (2026-09-27), so every call was
    # skipped and the usage card read "unavailable". Those fall back to asking the
    # control plane (#discovered_profile_arn).
    PROFILE_STATE_KEY = "api.codewhisperer.profile"

    # Refreshing the login, per login family. Both endpoints and every field name below
    # were read out of the CLI's own serializers in `kiro-cli-chat`; neither is
    # documented. The two families are told apart by the auth_kv row key the CLI wrote
    # (`kirocli:social:token` vs `kirocli:odic:token`), which is the ONLY thing that key
    # may ever be used for — gating credential validity on it is what once shipped this
    # runtime broken.
    #
    # Social (Google/GitHub): Kiro's own endpoint, the refresh token is the whole
    # request. Builder ID / IAM Identity Center: ordinary AWS SSO OIDC CreateToken,
    # signed with the client registration the CLI stored next to the token.
    SOCIAL_REFRESH_URL = "https://prod.us-east-1.auth.desktop.kiro.dev/refreshToken"
    OIDC_HOST_TEMPLATE = "https://oidc.%<region>s.amazonaws.com/token"
    SOCIAL_KEY_MARKER = ":social:"
    ODIC_KEY_MARKER = ":odic:"
    REGISTRATION_KEY_MARKER = "device-registration"

    # The CLI stores its token snake_case (measured on a live credential) but answers
    # refreshes camelCase, so a write-back has to translate rather than splice.
    # Anything the response does not mention is left as it was.
    REFRESH_RESPONSE_FIELDS = {
      "accessToken" => "access_token",
      "refreshToken" => "refresh_token",
      "profileArn" => "profile_arn"
    }.freeze

    # Run by python3 in the agent container (the base image ships it; there is no sqlite3
    # CLI). argv: the state database, then the handoff file, which is removed whatever
    # happens. A row the CLI has already renewed past the offered expiry is kept: the
    # container rotated on its own, and ours is the older token.
    TOKEN_SWAP_SCRIPT = <<~PYTHON
      import json, os, sqlite3, sys

      db_path, handoff_path = sys.argv[1], sys.argv[2]
      try:
          with open(handoff_path) as f:
              offered = json.load(f)
      finally:
          os.unlink(handoff_path)

      db = sqlite3.connect(db_path, timeout=10, isolation_level=None)
      try:
          db.execute("BEGIN IMMEDIATE")
          row = db.execute("SELECT value FROM auth_kv WHERE key = ?", (offered["key"],)).fetchone()
          if row is None:
              db.execute("ROLLBACK")
              sys.exit("no auth_kv row " + offered["key"])
          held = json.loads(row[0]).get("expires_at")
          fresh = json.loads(offered["value"]).get("expires_at")
          if held and fresh and db.execute("SELECT julianday(?) > julianday(?)", (held, fresh)).fetchone()[0]:
              db.execute("ROLLBACK")
              print("kept")
              sys.exit(0)
          db.execute("UPDATE auth_kv SET value = ? WHERE key = ?", (offered["value"], offered["key"]))
          db.execute("COMMIT")
          print("swapped")
      finally:
          db.close()
    PYTHON

    def self.default_config_paths
      [ "~/.kiro/settings/mcp.json", "~/.kiro/steering/" ]
    end

    def home_dir
      "/home/kiro"
    end

    # There is no single "config file" holding the credential — #auth_file_paths is what
    # the capture actually reads. This points at the state database so the generic
    # AgentCredentialsService#extract_from_container path still targets the right thing.
    def config_path
      state_path
    end

    def state_path        = "#{home_dir}/#{STATE_PATH}"
    def token_handoff_path = "#{home_dir}/.local/share/kiro-cli/.aixle-token-handoff.json"
    def cli_settings_path = "#{home_dir}/.kiro/settings/cli.json"
    def permissions_path  = "#{home_dir}/.kiro/settings/permissions.yaml"
    def hooks_path        = "#{home_dir}/.kiro/hooks/aixle-telemetry.json"

    # The state database is the whole credential — there is nothing else to capture.
    def auth_file_paths
      [ state_path ]
    end

    # Kiro's access token lasts about an hour, and both renewal paths are implemented
    # here: a social login (Google/GitHub) against Kiro's own refreshToken endpoint, a
    # Builder ID / Identity Center login against AWS SSO OIDC CreateToken. Before that it
    # was the one shipped runtime whose token simply died an hour after login.
    def credential_lifecycle
      { expiry: :token, refresh: :server, rotation: :rotating, nominal_ttl: 1.hour }.freeze
    end

    # Rotation is a property of the login family, not of the runtime. A Builder ID / IAM
    # Identity Center login (`kirocli:odic:token`) refreshes through AWS SSO OIDC
    # CreateToken, which leaves the refresh token as it was: measured, one
    # refresh token served three refreshes from two holders. A social login refreshes
    # through Kiro's own endpoint and was not measured, so it, and any login whose
    # family cannot be read, stays :rotating. The row key is used for this refresh
    # family decision only, never for validity (see the note at SOCIAL_REFRESH_URL).
    def rotation_for(config = nil)
      key = auth_rows(decoded_state(config))[:key].to_s
      key.include?(ODIC_KEY_MARKER) ? :static : credential_lifecycle[:rotation]
    end

    def auth_watch_path
      state_path
    end

    # Neither of the watcher's older modes works on this runtime, so it uses the byte
    # marker instead. `__present__` means "the watched file exists and is non-empty",
    # and Kiro's SQLite database is created on the CLI's first run, before the user has
    # seen a device code — the auth terminal would close mid-login. The JSON-key mode
    # cannot parse a binary file at all.
    #
    # What does work is the token payload's own field names. Measured on CLI 2.21.3
    # across all three states of one container:
    #
    #   fresh container, no login    — no marker, no `kirocli:*` row
    #   device code shown, unapproved — `kirocli:odic:device` row, still no marker
    #   login finished                — `access_token` and `refresh_token` present
    #
    # so the marker appears only on success. The row's KEY is not usable for this: it
    # is named after the login method (`kirocli:odic:token` for Builder ID,
    # `kirocli:social:token` for a social login), which is what made an earlier
    # key-name gate discard real credentials. The OAuth field names inside the value
    # do not vary.
    #
    # An organisation (IAM Identity Center) login has a fourth state: the token is
    # written, then the CLI asks the user to pick a profile and only then writes the
    # PROFILE_STATE_KEY row. Completing on the token alone closed the terminal at that
    # prompt and saved a login every later session rejects with "No profile
    # selected". So every marker must be present, here and in the watcher.
    AUTH_MARKERS = [ "__contains__:access_token", "__contains__:refresh_token",
                     "__contains__:#{PROFILE_STATE_KEY}" ].freeze

    def auth_required_keys
      AUTH_MARKERS
    end

    # Server-side twin of the watcher check, run against each captured file. Both
    # halves matter: the content has to be the state database (that database IS the
    # credential), and it has to hold a token. A database captured from a login the
    # user abandoned parses fine and carries only the device registration — persisting
    # it would leave the runtime looking configured while every session starts signed
    # out, which is exactly the failure this runtime shipped with once.
    def auth_complete?(config_content)
      sqlite_blob?(config_content) && contains_auth_markers?(config_content)
    end

    # The state database as an opaque base64 blob, plus the whoami payload as a label.
    # Called once per captured file; the results are merged by
    # AgentBaseStrategy#build_credentials_from_files.
    def extract_credentials(config_content)
      return {} if config_content.blank?

      if sqlite_blob?(config_content)
        return { "state_b64" => Base64.strict_encode64(config_content.dup.force_encoding(Encoding::BINARY)) }
      end

      {}
    end

    # Every Kiro login spends its plan's credits.
    def billing_profile(credentials)
      { "billing_mode" => "subscription" } if credentials["state_b64"].present?
    end

    # Not meaningful for this runtime: the credential is a binary blob, not a document
    # the CLI merges. #config_files is what actually writes the container's state.
    def generate_config(credentials, _workflow_config = {})
      credentials
    end

    # Files seeded into a session container before the CLI launches: the login database
    # at the path the CLI reads, and an MCP config for SessionContextService to merge
    # into. User scope (~/.kiro/settings/mcp.json) is loaded for every session, so no
    # custom agent definition is needed to pick the servers up.
    def config_files(credentials, workflow_config = {})
      files = {
        mcp_config_path => { "mcpServers" => {} }.to_json,
        cli_settings_path => CLI_SETTINGS.to_json,
        permissions_path => PERMISSIONS_POLICY.to_yaml
      }

      state = decoded_state(credentials)
      files[state_path] = state if state.present?
      files[hooks_path] = telemetry_hooks.to_json if workflow_config[:full_telemetry]
      files
    end

    # Kiro's own export carries credits only; its hooks see the prompts and every tool
    # call with its input and result, for a session with full telemetry
    # (TerminalSession#full_telemetry?). A global hook (~/.kiro/hooks) runs next to any the
    # repository brings.
    HOOK_EVENTS = %w[SessionStart UserPromptSubmit PreToolUse PostToolUse Stop SessionEnd].freeze

    def telemetry_hooks
      hooks = HOOK_EVENTS.map do |event|
        { "name" => "aixle-telemetry-#{event}", "trigger" => event, "timeout" => 5,
          "action" => { "type" => "command", "command" => otlp_hook_command("kiro-cli", event) } }
      end
      { "version" => "v1", "hooks" => hooks }
    end

    # Never a file for this runtime: the only file carrying the token is the state
    # database, and writing it over a running container replaces the store the CLI holds
    # open — along with everything it recorded since launch. #deliver_credential edits
    # the one row instead.
    def credential_files(_credentials)
      {}
    end

    def credential_deliverable?(credentials)
      auth_rows(decoded_state(credentials))[:token].present?
    end

    # Swaps the refreshed token into the container's own database, in a transaction the
    # CLI's locking respects, and leaves every other row alone. The token travels in a
    # 0600 file rather than on the command line: on Kubernetes the exec command is part
    # of the request URL the API server logs.
    def deliver_credential(runtime, container_id, credentials)
      rows = auth_rows(decoded_state(credentials))
      return false if rows[:token].blank?

      payload = { "key" => rows[:key], "value" => rows[:token].to_json }.to_json
      return false unless runtime.write_file(container_id, token_handoff_path, payload,
                                             mode: 0o600, uid: container_uid, gid: container_uid)

      stdout, stderr, status = runtime.exec(
        container_id, [ "python3", "-c", TOKEN_SWAP_SCRIPT, state_path, token_handoff_path ],
        stdout: true, stderr: true
      )
      return true if status.to_i.zero?

      Rails.logger.warn("[KiroCliAdapter] token swap failed (#{status}): #{Array(stderr).join.strip.presence || Array(stdout).join.strip}")
      false
    end

    # Seeded before the login runs. The MCP config is not needed to sign in — it is
    # here because writing it creates ~/.kiro, which the login command's marker
    # redirect would otherwise have to `mkdir` for itself. The settings come along so
    # the login terminal does not self-update mid-flow either.
    def auth_setup_files
      {
        mcp_config_path => { "mcpServers" => {} }.to_json,
        cli_settings_path => CLI_SETTINGS.to_json,
        permissions_path => PERMISSIONS_POLICY.to_yaml
      }
    end

    # Both modes run the TUI, so an automatic session can be watched and steered in its
    # terminal like every other runtime's. The V3 TUI takes the prompt
    # AgentSessionStrategy appends as its first message (measured on 2.32.0 and 2.34.0;
    # 2.21.3 ignored it, which is why automatic sessions used to run `--no-interactive`,
    # whose pane shows only `[tool] status:` lines).
    #
    # What the TUI brings with it is the agent server's own stop-and-ask: after a tool
    # fails 7 times in a row it opens a "Question" dialog for a person, whatever the
    # session's instructions say, where headless mode carries on without an answer.
    # InteractivePromptDetector fails an automatic session parked on that dialog.
    #
    # `--trust-all-tools` is what makes the container the sandbox, as it is for every
    # other runtime here; its startup confirmation is pre-answered in CLI_SETTINGS.
    #
    # `--trust-workspace` answers the "Trust this workspace?" screen 2.33.0 put in front
    # of every V3 TUI session; neither `--trust-all-tools` nor any CLI_SETTINGS
    # key skips it (checked live on 2.34.0). The flag only exists from 2.34.0 — older
    # releases refuse the whole command — so it moves with the pin.
    #
    # `--effort` (2.6 and later) takes low|medium|high|xhigh|max. Which of them a model
    # has is the model's: on 2.34.0 claude-sonnet-4.6 has no xhigh, and `auto` and the
    # Haiku models none. A level the model does not take is a warning, not an error.
    # Resume: the history loads in a new container (measured 2026-11-20; the account
    # was out of quota, so recall itself was not shown).
    def conversation_paths = %w[.kiro/sessions .kiro/session-index]
    def conversation_id_command = "ls -td .kiro/sessions/*/sess_*/ 2>/dev/null | head -1 | xargs -r basename"
    def resume_arguments(id) = "--resume-id #{id}"

    # `kiro-cli acp` refuses --model, --effort and the --trust flags on V3: the bridge sets
    # model and effort among the session's config options and grants what Kiro asks. Left to
    # itself Kiro picks V2, which speaks another protocol, for ACP clients it knows to need it
    # and where V3 cannot run, so the engine is named.
    def chat_command(mode:, model: nil, effort: nil, resume: nil)
      ChatCommand.new(dialect: "acp", command: "kiro-cli acp --agent-engine v3", model: model, effort: effort)
    end

    def session_command(mode:, model: nil, effort: nil)
      flags = [ "--trust-all-tools", "--trust-workspace" ]
      flags << "--model #{Shellwords.shellescape(model)}" if model.present?
      flags << "--effort #{Shellwords.shellescape(effort)}" if effort.present?

      "kiro-cli #{V3_FLAG} chat #{flags.join(' ')}"
    end

    # Context file: a steering document. `~/.kiro/steering/` is loaded on every CLI
    # session in every directory — and on the CLI the `inclusion:` frontmatter modes
    # are ignored, so everything in it is always in context. That keeps /workspace
    # clean, unlike an AGENTS.md, which would have to live in the user's repository.
    def context_file_path
      "#{home_dir}/.kiro/steering/aixle-session-context.md"
    end

    # skills.sh agent id for `npx skills add --agent kiro-cli`.
    def skills_agent_name
      "kiro-cli"
    end

    # Where `skills add -g -a kiro-cli` puts a skill. Kiro implements the open Agent
    # Skills standard, so a SKILL.md written here is discovered unchanged.
    def skills_install_path
      "#{home_dir}/.kiro/skills"
    end

    def mcp_config_path
      "#{home_dir}/.kiro/settings/mcp.json"
    end

    # MCP config: merged into ~/.kiro/settings/mcp.json. Kiro infers the transport from
    # which fields are present — `command` for stdio, `url` for remote HTTP/SSE — so
    # there is no type field. Remote servers take a `headers` map, which is how the
    # internal aixle-tools server receives its bearer token.
    def mcp_config(servers)
      mcp_servers = servers.each_with_object({}) do |s, acc|
        entry = {}
        if s.transport.to_s == "stdio"
          entry["command"] = s.command if s.respond_to?(:command)
          entry["args"] = mcp_stdio_args(s) if s.respond_to?(:args) && s.args.present?
          env = mcp_stdio_env(s)
          entry["env"] = env if env.present?
        else
          entry["url"] = loopback_url(s.url) if s.url.present?
          entry["headers"] = s.headers if s.headers.present? && s.headers.any?
        end
        entry["disabled"] = false
        acc[MCPServer.config_key_for(s.name)] = entry
      end

      { mcp_config_path => { "mcpServers" => mcp_servers }.to_json }
    end

    def mcp_merge_strategy
      :merge_json
    end

    # A KIRO_API_KEY left in the environment is a credential for a different account,
    # and this runtime never holds one — every login here is the device-code flow.
    def conflicting_env_keys(_credentials)
      %w[KIRO_API_KEY]
    end

    # =================================================================
    # Available Models
    # =================================================================

    # The catalogue is per account and Kiro's published model list disagrees with it, so
    # a hard-coded list would be wrong for real users: this asks the account. The API
    # answers first: it lists what `--list-models` prints (compared 2026-12-02), the
    # server is what rejects a model the account lacks, and only the API carries each
    # model's reasoning effort. The catalogue the CLI captured is only as new as the
    # credential's last login or interactive session, so it stands in only when the API
    # is silent, without levels (nil: the registry's rule stands in), and as a fallback
    # it is cached briefly. The CLI's JSON is snake_case and the API's camelCase —
    # #model_entry reads both.
    def fetch_available_models_with_source(credentials, credential: nil)
      body = api_call(credentials, LIST_MODELS_TARGET) || {}
      live = Array(body["models"]).select { |model| model.is_a?(Hash) }
      if live.any?
        models = live.filter_map { |model| model_entry(model)&.merge(reasoning_effort_levels: catalogue_effort_levels(model)) }
        return { models: models, source: :api }
      end

      captured = Array(credential&.metadata&.dig(MODELS_METADATA_KEY)).presence || [ body["defaultModel"] ].compact
      { models: captured.filter_map { |model| model_entry(model)&.merge(reasoning_effort_levels: nil) }, source: :fallback }
    end

    def fetch_available_models(credentials, credential: nil)
      fetch_available_models_with_source(credentials, credential: credential)[:models]
    end

    # Facts worth keeping on the credential that a container is the cheapest place to
    # learn: the catalogue as the CLI reports it (already in the shape its own sessions
    # accept), and — at login only — the credit counter this account starts from.
    def collect_credential_metadata(runtime, container, credential, phase)
      extras = {}

      command = [ "kiro-cli", V3_FLAG, "chat", "--list-models", "--format", "json" ]
      stdout, _stderr, status = runtime.exec(container, command, stdout: true, stderr: true)
      if status.to_i.zero?
        models = Array(parse_json(Array(stdout).join)["models"]).select { |m| m.is_a?(Hash) && model_id_of(m).present? }
        extras[MODELS_METADATA_KEY] = models if models.any?
      end

      phase == :auth ? extras.merge(seeded_credit_baseline(credential)) : extras
    rescue StandardError => e
      Rails.logger.warn("[KiroCliAdapter] could not read the model catalogue: #{e.class}: #{e.message}")
      {}
    end

    # Cost is a delta, so the very first session has nothing to subtract from and would
    # report no cost at all. Seed the baseline at login, and only at login: from then on
    # #collect_usage owns the key, and this hook runs BEFORE it during session cleanup —
    # writing the current reading here would make that very session measure zero.
    def seeded_credit_baseline(credential)
      return {} if credential.blank? || credential.metadata&.key?(LAST_CREDITS_KEY)

      usage = credit_usage(credential.config_data)
      return {} if usage.blank?

      { LAST_CREDITS_KEY => usage[:used] }
    end

    # =================================================================
    # Token refresh
    # =================================================================

    # When the stored access token dies. Kiro writes it as an ISO8601 `expires_at`
    # inside the token row, so the platform can show a real expiry and the refresh
    # sweep can pick this credential up before a session needs it.
    #
    # This only became safe to report once #refresh! existed: the access token lasts
    # about an hour, the CLI renews it inside the container, and a session's cleanup
    # re-captures the result. Reporting an expiry without renewing it server-side would
    # paint a perfectly working credential "expired" an hour after login.
    def token_expires_at(credentials)
      expiry_ms(auth_record(decoded_state(credentials))["expires_at"])
    end

    # The state database is the whole credential, so it is what rotates; the profile it
    # is signed in to must stay the same.
    def rotatable_credential_keys = %w[state_b64]

    def binary_writeback_path?(path) = path == state_path

    def credential_identity(credentials)
      auth_record(decoded_state(credentials))["profile_arn"].presence
    end

    # Renew the login without a container. The credential is the CLI's SQLite database,
    # so the refreshed token is written back into the row it came from and the whole
    # database is re-stored — the CLI must find it exactly where it left it.
    def perform_refresh!(credential, margin_ms: nil)
      blob = decoded_state(credential.config_data)
      rows = auth_rows(blob)
      token = rows[:token]
      return { status: :not_needed, detail: "no stored login", permanent: false } if token.blank?
      return { status: :not_needed, detail: nil, permanent: false } unless refresh_due?(token, margin_ms)

      response = if rows[:key].to_s.include?(SOCIAL_KEY_MARKER)
        refresh_social(token)
      else
        refresh_oidc(token, rows[:registration])
      end
      return response if response[:status] == :error

      updated = apply_refresh(token, response[:body])
      blob = blob_with_token(blob, rows[:key], updated)
      return { status: :error, detail: "could not write the refreshed token back", permanent: false } if blob.blank?

      persist_refreshed!(credential, { "state_b64" => Base64.strict_encode64(blob) })
      { status: :refreshed, detail: nil, permanent: false, persisted: true }
    rescue StandardError => e
      Rails.logger.warn("[KiroCliAdapter] refresh failed: #{e.class}: #{e.message}")
      { status: :error, detail: "#{e.class}: #{e.message}", permanent: false }
    end

    # An IAM Identity Center login captured before AUTH_MARKERS required the profile
    # has a token but no profile row. V3 then refuses to hand its agent a token at all —
    # "Auth refresh callback failed: … Failed to verify authentication. Please log in
    # again" on every prompt, with a perfectly valid token — until that `state` row
    # exists. Measured on CLI 2.24.0: writing the row into a running container fixes
    # it within seconds, so the launch writes it into the stored login instead.
    def repair_credential!(credential)
      token = auth_record(decoded_state(credential.config_data))
      return false if token["access_token"].blank? || token["profile_arn"].present?

      profile = discovered_profile(token["access_token"])
      return false if profile.blank?

      credential.with_lock do
        blob = decoded_state(credential.config_data)
        next false if auth_record(blob)["profile_arn"].present?

        repaired = blob_with_profile(blob, profile)
        next false if repaired.blank?

        credential.update!(config_data: credential.config_data.merge("state_b64" => Base64.strict_encode64(repaired)))
        Rails.logger.info("[KiroCliAdapter] stored the profile the login did not on credential #{credential.id}")
        true
      end
    rescue StandardError => e
      Rails.logger.warn("[KiroCliAdapter] could not store the login's profile: #{e.class}: #{e.message}")
      false
    end

    # =================================================================
    # Usage / cost
    # =================================================================

    # Credits the account has spent so far this billing period, and what a credit is
    # worth. Kiro publishes no per-request token counts, so a session's cost is the
    # movement of this counter across the session (see #collect_usage).
    def credit_usage(credentials)
      body = api_call(credentials, USAGE_LIMITS_TARGET)
      return nil if body.blank?

      breakdown = Array(body["usageBreakdownList"]).find { |b| b["resourceType"] == CREDIT_RESOURCE_TYPE }
      return nil if breakdown.blank?

      credit_breakdown(body)
    end

    # The same reading, in the shape the profile's usage card speaks
    # (Agents::SubscriptionUsageService). Kiro has no rolling windows like Claude's
    # five-hour bucket: it has one credit allowance per billing period, so that is the
    # single "window", carrying the raw counts as well as the percentage — a plan
    # measured in credits is most useful as "N of M left", not as a bare percentage.
    def fetch_subscription_usage(credentials)
      body = api_call(credentials, USAGE_LIMITS_TARGET)
      return { status: "unavailable" } if body.blank?

      usage = credit_breakdown(body)
      return { status: "unavailable" } if usage.blank?

      { status: "ok", windows: [ credit_window(usage, body) ], extra_usage: overage_usage(body) }
    end

    # Cost comes from credits, not from token counts — Kiro emits none outside headless
    # stream-json. #ingest_usage prices a session from the CLI's telemetry, but only
    # `--no-interactive` exports `kiro_cli_credits_consumed`: the TUI, which every
    # session runs, sends it nowhere we can read (measured on 2.34.0 and 3.0.0). The
    # rest are read at cleanup (#collect_usage), in this order.
    #
    # Each Kiro session's transcript carries its running cost as a `creditSplit`
    # metadata entry (`main`, `delegated` for sub-agents, `auxiliary` for the title
    # call), rewritten after every model call. It is the one record that covers both
    # model APIs a server-side Kiro experiment assigns a session to: `CreateResponse`
    # (`/v1/responses`, below) and `GenerateAssistantResponse`, an event stream on `/`
    # whose `meteringEvent` the MITM log does not keep. A session on the second has
    # nothing else to price it but the account counter. On 3.5.0 its total matched the
    # response credits to four decimal places on every session that had both.
    #
    # A `/v1/responses` stream's final event carries `usage["kiro:credits"]`, and the
    # MITM proxy keeps those bodies whole; their sum matched the TUI's own
    # "Credits: … session" line on 2.34.0 and 3.0.0.
    #
    # Older CLIs also post a `usageSummary` activity per turn to `/agents/activity`,
    # carrying `promptTurnSummaries[].usage`; 3.0 no longer does.
    #
    # Without any of them the fallback is the movement of the account's credit counter
    # since the previous reading. It agreed with the CLI's own figure to four decimal
    # places on a measured session (0.5174 credits), but it is per ACCOUNT: every
    # credential signed in to the account books what all the others spent since its own
    # last reading, several times the real figure once a few agents share one login. So
    # it is the fallback, not the source.
    # Price a batch of the CLI's own telemetry. Called by UsageStatisticsService for
    # every OTLP payload whose resource carries this session's token.
    #
    # This is the primary cost source for the runtime: `kiro_cli_credits_consumed` is
    # what the CLI itself charged the account for this session, per turn, with the model
    # attached — exact, attributable, and free of the account-wide contamination the
    # credit-counter fallback suffers from. The metric is DELTA, so each batch is new
    # spend and the accumulator adds it.
    def ingest_usage(payload, terminal_session)
      events = otlp_credit_events(payload, terminal_session)
      return :accepted if events.empty?

      UsageStatistics::Accumulator.record(
        terminal_session: terminal_session, events: events, source: "kiro_credits"
      )
    end

    def collect_usage(terminal_session, artifacts = {})
      credential = SessionCompany.agent_credentials_for(terminal_session).find_by(agent_type: "kiro_cli")
      usage = credit_usage(credential&.config_data || {})
      previous = credential&.metadata&.dig(LAST_CREDITS_KEY)

      # Advance the counter even when something else carries the cost, so the next
      # session's fallback still has a fresh baseline to subtract from.
      if usage.present? && credential.present?
        credential.update_column(:metadata, (credential.metadata || {}).merge(LAST_CREDITS_KEY => usage[:used]))
      end

      # The CLI's telemetry is the accurate source and it has been streaming in all
      # session. If it priced this session, nothing coarser may touch the row.
      if priced_by_telemetry?(terminal_session)
        Rails.logger.info("[KiroCliAdapter] session #{terminal_session.id}: already priced from telemetry")
        return
      end

      return if price_from_transcripts(terminal_session, artifacts, credential: credential, usage: usage)

      responses = response_credits(artifacts[MITM_LOG_KEY])
      if responses.any?
        record_credit_usage(terminal_session, credential, usage,
                            credits: responses.sum { |r| r[:credits] },
                            events: responses,
                            source: "mitm_response_credits")
        return
      end

      turns = turn_summaries(artifacts[MITM_LOG_KEY])
      if turns.any?
        record_credit_usage(terminal_session, credential, usage,
                            credits: turns.sum { |t| t[:credits] },
                            events: turns,
                            source: "agent_activity_usage_summary")
        return
      end

      if usage.blank?
        Rails.logger.info("[KiroCliAdapter] session #{terminal_session.id}: no turn summaries and no credit reading, leaving cost unset")
        return
      end

      if previous.blank?
        Rails.logger.info("[KiroCliAdapter] session #{terminal_session.id}: first reading (#{usage[:used]} credits), no delta yet")
        return
      end

      record_credit_usage(terminal_session, credential, usage,
                          credits: [ usage[:used] - previous.to_f, 0.0 ].max,
                          events: [],
                          source: "get_usage_limits_delta")
    end

    # The MITM proxy records the CLI's own calls to the Kiro service; #collect_usage
    # reads each model response's credits from them.
    # Kiro's CLI exports OpenTelemetry, and where it exports to is configurable — so the
    # platform points it at its own collector, the same one Claude Code reports into.
    # `OTEL_RESOURCE_ATTRIBUTES` is honoured by its SDK (verified against 2.21.3), which
    # is what lets UsageStatisticsService route a batch back to this session.
    #
    # Redirecting it is also what keeps a customer's session out of Kiro's analytics:
    # the export's default target is the vendor's own collector, so pointing it here
    # moves that traffic rather than copying it. `KIRO_DISABLE_TELEMETRY` is deliberately
    # not set — measured, it stops this export too, taking the cost figures with it.
    #
    # `callbacks` are the session's callback addresses (ContainerRuntime::CallbackUrls).
    # A session without an OTLP endpoint (a runner session: its proxy has no OTLP route
    # yet) gets `KIRO_DISABLE_TELEMETRY` instead, so the export does not fall back to the
    # vendor's collector.
    def default_env_vars(session, callbacks:)
      {
        # Opens 127.0.0.1:MCP_FORWARD_PORT onto the platform's MCP service, which is
        # what makes the loopback URL in mcp.json resolve. See #loopback_url.
        "MCP_FORWARD_PORT" => MCP_FORWARD_PORT.to_s,
        "MCP_FORWARD_TARGET" => mcp_forward_target(callbacks[:mcp]),
        "MCP_PROXY_FORWARD_PORT" => MCP_PROXY_FORWARD_PORT.to_s,
        "MCP_PROXY_FORWARD_TARGET" => mcp_forward_target(callbacks[:mcp_proxy]),
        **telemetry_env(session, callbacks[:otel])
      }.compact_blank
    end

    def telemetry_env(session, endpoint)
      return { "KIRO_DISABLE_TELEMETRY" => "1" } if endpoint.nil?

      {
        "KIRO_TELEMETRY_OTEL" => "1",
        "KIRO_TELEMETRY_OTLP_ENDPOINT" => endpoint,
        "KIRO_TELEMETRY_EXPORT_INTERVAL_MS" => OTEL_EXPORT_INTERVAL_MS,
        "OTEL_RESOURCE_ATTRIBUTES" => UsageStatistics::SessionKey.resource_attributes(session),
        **otlp_hook_env(session, endpoint)
      }
    end

    # Kiro's own hosts only. Everything the agent does against AWS goes through the same
    # proxy, so tracking `amazonaws.com` logs the bodies of the `aws` CLI's answers and of
    # image layers pulled from S3 too, which can pass the 1 GB a stored log may hold.
    def mitm_tracked_domains
      %w[kiro.dev]
    end

    # What #collect_usage reads: the credits on each model response, and the turn
    # summaries older CLIs post to `/agents/activity`.
    def mitm_logged_bodies
      %w[response:kiro.dev/v1/responses request:kiro.dev/agents/activity]
    end

    def session_log_paths
      super + %w[/var/log/mitm/http.log] + agent_log_paths
    end

    # A session's cost covering both model APIs is only in its transcripts' `creditSplit`
    # (#collect_usage); a sub-agent's transcript holds its own calls. The server logs stay out.
    def transcript_for_insights?(name) = name.match?(/\Asess_[^\/]+\.(?:messages|sub-[^\/]+)\.jsonl\z/)

    # Kiro keeps the ids in directory names and gives every file the same basename, so
    # the bare basename would store every transcript as `messages.jsonl` and every server
    # log as `kiro.log` — rows that neither tell sessions apart nor match the
    # `conversationId` (`sess_<id>`) the server log carries. Fold the id into the name:
    #
    #   sessions/<hash>/sess_<id>/messages.jsonl              → sess_<id>.messages.jsonl
    #   sessions/<hash>/sess_<id>/sub-executions/<uuid>.jsonl → sess_<id>.sub-<uuid>.jsonl
    #   logs/<start timestamp>/kiro.log                       → <start timestamp>-kiro.log
    def session_log_name(path)
      relative = path.delete_prefix("#{home_dir}/.kiro/")

      case relative
      when %r{\Asessions/[^/]+/(sess_[^/]+)/messages\.jsonl\z}
        "#{Regexp.last_match(1)}.messages.jsonl"
      when %r{\Asessions/[^/]+/(sess_[^/]+)/sub-executions/([^/]+)\.jsonl\z}
        "#{Regexp.last_match(1)}.sub-#{Regexp.last_match(2)}.jsonl"
      when %r{\Alogs/([^/]+)/([^/]+\.log)\z}
        "#{Regexp.last_match(1)}-#{Regexp.last_match(2)}"
      else
        super
      end
    end

    # What a failed tool call leaves behind. The pane says only `[tool] status: Failed:
    # Read File` (`--no-interactive`) or redraws it as ANSI (the TUI); the agent server
    # keeps the reason in places of its own, checked on CLI 2.32.0 (session 44788,
    # 2026-10-28) and 2.34.0 (TUI):
    #
    #   * ~/.kiro/sessions/<workspace hash>/sess_<id>/messages.jsonl — the transcript:
    #     every `tool_call` with its args and every `tool_result` with `success` and the
    #     tool's own output, e.g. `"content":"Caught error reading: ENOENT: …",
    #     "success":false`;
    #   * ~/.kiro/sessions/<workspace hash>/sess_<id>/sub-executions/<uuid>.jsonl — one
    #     transcript per sub-agent run, with that sub-agent's own `tool_call`s and
    #     `tool_result`s. The parent's messages.jsonl holds only the delegation, and the
    #     server log records no `error` line for a sub-agent's failed tool;
    #   * ~/.kiro/logs/<start timestamp>/*.log — the agent server's JSON log (`kiro.log`,
    #     level `error` per failed tool, tagged with the session id) and its MCP log.
    def agent_log_paths
      [ "#{home_dir}/.kiro/sessions/*/sess_*/messages.jsonl",
        "#{home_dir}/.kiro/sessions/*/sess_*/sub-executions/*.jsonl",
        "#{home_dir}/.kiro/logs/*/*.log" ]
    end

    private

    # The bearer token and profile ARN, read out of the stored state database on demand
    # rather than copied into the credential beside it. The blob is the single source of
    # truth and it is re-captured at every session cleanup (the CLI refreshes its own
    # token in the container), so a stored copy would only ever be a staler duplicate of
    # a secret we already hold.
    #
    # The two halves live in two different tables, and both are needed: `auth_kv` holds
    # the token, while the profile ARN — which every API call must carry, and which
    # names the region those calls go to — is a row in `state` under
    # PROFILE_STATE_KEY. Reading only the token yields a record the API rejects.
    #
    # The auth_kv row key depends on how the user signed in — Builder ID writes
    # `kirocli:odic:token`, a social login `kirocli:social:token` — so every row is read
    # and the one carrying an access token wins, rather than matching a name.
    def auth_record(blob)
      return {} if blob.blank?

      with_state_database(blob) do |db|
        token = token_row(db)
        return {} if token.blank?

        # The `state` table is what the CLI itself reads, so it wins; the token row is
        # the fallback, because a social refresh hands the profile ARN back with the
        # new token and that is the only place we can have stored it.
        return token.merge("profile_arn" => profile_arn_from(db) || token["profile_arn"]).compact
      end
      {}
    rescue SQLite3::Exception => e
      Rails.logger.warn("[KiroCliAdapter] could not read the state database: #{e.class}: #{e.message}")
      {}
    end

    # One open of the state database for everything a refresh needs: which row holds
    # the token (its key names the login family), the token itself, and — for a Builder
    # ID / IdC login — the client registration CreateToken has to be signed with.
    def auth_rows(blob)
      return {} if blob.blank?

      with_state_database(blob) do |db|
        rows = db.execute("SELECT key, value FROM auth_kv")
        token_key, token = rows.lazy.filter_map { |(k, v)|
          parsed = parse_json(v)
          [ k, parsed ] if parsed.is_a?(Hash) && parsed["access_token"].present?
        }.first
        registration = rows.lazy.filter_map { |(k, v)|
          parse_json(v) if k.to_s.include?(REGISTRATION_KEY_MARKER)
        }.first

        return { key: token_key, token: token, registration: registration || {} }
      end
      {}
    rescue SQLite3::Exception => e
      Rails.logger.warn("[KiroCliAdapter] could not read the state database: #{e.class}: #{e.message}")
      {}
    end

    # Refresh only when the token is close enough to expiry to be worth a round trip.
    # A token with no readable expiry is always refreshed: not knowing is not a reason
    # to let it die.
    def refresh_due?(token, margin_ms)
      expiry = expiry_ms(token["expires_at"])
      return true if expiry.blank? || margin_ms.blank?

      expiry <= ((Time.current.to_f * 1000).round + margin_ms.to_i)
    end

    # Social logins (Google/GitHub) renew against Kiro's own endpoint, where the refresh
    # token is the entire request.
    def refresh_social(token)
      post_json(URI(SOCIAL_REFRESH_URL), { refreshToken: token["refresh_token"] })
    end

    # Builder ID and IAM Identity Center are ordinary AWS SSO OIDC: CreateToken signed
    # with the client the CLI registered at login. Without that registration there is
    # nothing to sign with and the user has to log in again.
    def refresh_oidc(token, registration)
      client_id = registration["client_id"] || registration["clientId"]
      client_secret = registration["client_secret"] || registration["clientSecret"]
      if client_id.blank? || client_secret.blank?
        return { status: :error, detail: "no client registration stored for an IdC login", permanent: true }
      end

      region = registration["region"].presence || region_from(token["profile_arn"])
      post_json(URI(format(OIDC_HOST_TEMPLATE, region: region)), {
        clientId: client_id, clientSecret: client_secret,
        grantType: "refresh_token", refreshToken: token["refresh_token"]
      })
    end

    # A refused refresh token is permanent — the sweep should stop retrying and make the
    # user log in again — while anything else is worth another sweep. The social endpoint
    # refuses a revoked login with a bare 401 `{"message":"Bad credentials"}` (prod,
    # 2026-11-23), naming no exception type, so the status code counts as well.
    PERMANENT_REFRESH_ERRORS = %w[InvalidGrantException UnauthorizedClientException ExpiredTokenException].freeze
    PERMANENT_REFRESH_STATUSES = %w[400 401].freeze

    def post_json(uri, payload)
      request = Net::HTTP::Post.new(uri)
      request["Content-Type"] = "application/json"
      request.body = payload.compact.to_json

      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 15) do |http|
        http.request(request)
      end
      return { status: :ok, body: JSON.parse(response.body) } if response.is_a?(Net::HTTPSuccess)

      body = response.body.to_s
      permanent = PERMANENT_REFRESH_ERRORS.any? { |marker| body.include?(marker) } ||
                  PERMANENT_REFRESH_STATUSES.include?(response.code)
      { status: :error, detail: "#{response.code}: #{body.truncate(200)}", permanent: permanent }
    end

    # Translate the camelCase response onto the snake_case row the CLI reads, keeping
    # every field the response did not mention. `expiresIn` is seconds from now; the
    # row stores an absolute ISO8601 instant.
    def apply_refresh(token, body)
      updated = token.merge(REFRESH_RESPONSE_FIELDS.filter_map { |from, to|
        [ to, body[from] ] if body[from].present?
      }.to_h)

      seconds = body["expiresIn"]
      updated["expires_at"] = seconds.present? ? seconds.to_i.seconds.from_now.utc.iso8601 : updated["expires_at"]
      updated
    end

    # Write the refreshed token back into the row it came from and hand back the whole
    # database. SQLite is edited on a temp copy and read back as bytes, because the
    # credential IS those bytes.
    def blob_with_token(blob, key, token)
      with_state_database(blob, readonly: false) do |db, path|
        # An UPDATE runs whatever triggers the file declares. The CLI's own database has
        # none on this table; one that does was not written by the CLI.
        if db.get_first_value("SELECT count(*) FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'auth_kv'").to_i.positive?
          raise UntrustedState, "auth_kv carries triggers"
        end

        db.execute("UPDATE auth_kv SET value = ? WHERE key = ?", [ token.to_json, key ])
        db.close
        return File.binread(path)
      end
      nil
    rescue SQLite3::Exception => e
      Rails.logger.warn("[KiroCliAdapter] could not write the refreshed token: #{e.class}: #{e.message}")
      nil
    end

    # The row in the shape the CLI writes it: snake_case, unlike the API's answer.
    def blob_with_profile(blob, profile)
      value = { "arn" => profile["arn"], "profile_name" => profile["profileName"] }.compact.to_json
      with_state_database(blob, readonly: false) do |db, path|
        if db.get_first_value("SELECT count(*) FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'state'").to_i.positive?
          raise UntrustedState, "state carries triggers"
        end

        db.execute("INSERT OR IGNORE INTO state (key, value) VALUES (?, ?)", [ PROFILE_STATE_KEY, value ])
        db.close
        return File.binread(path)
      end
      nil
    end

    # The database comes back from the container, which is the thing that may be
    # compromised, so it is opened as a hostile file: it must be a SQLite database of a
    # plausible size, pass quick_check, and its schema is not trusted — views and
    # triggers may not call functions with side effects (trusted_schema).
    def with_state_database(blob, readonly: true)
      raise UntrustedState, "not a SQLite database" unless sqlite_blob?(blob)
      raise UntrustedState, "#{blob.bytesize} bytes" if blob.bytesize > MAX_STATE_BYTES

      Tempfile.create([ "kiro-state", ".sqlite3" ]) do |file|
        file.binmode
        file.write(blob)
        file.flush

        db = SQLite3::Database.new(file.path, readonly: readonly)
        begin
          db.execute("PRAGMA trusted_schema = OFF")
          db.execute("PRAGMA cell_size_check = ON")
          raise UntrustedState, "failed quick_check" unless db.get_first_value("PRAGMA quick_check") == "ok"

          yield db, file.path
        ensure
          db.close unless db.closed?
        end
      end
    end

    def token_row(db)
      db.execute("SELECT value FROM auth_kv").each do |(value)|
        parsed = parse_json(value)
        return parsed if parsed.is_a?(Hash) && parsed["access_token"].present?
      end
      nil
    end

    # `{"arn":"arn:aws:codewhisperer:us-east-1:…:profile/XXXX","profile_name":"…"}`,
    # written when the CLI fetches profiles at the end of the login.
    def profile_arn_from(db)
      row = db.execute("SELECT value FROM state WHERE key = ?", [ PROFILE_STATE_KEY ]).first
      parse_json(row&.first).then { |parsed| parsed.is_a?(Hash) ? parsed["arn"].presence : nil }
    rescue SQLite3::Exception
      nil
    end

    # AWS-JSON 1.0: one POST, the operation in a header, the payload in the body.
    # Returns the parsed body, or nil for anything that is not a clean 200 — an expired
    # access token is an ordinary outcome here (the CLI refreshes its own token inside
    # the container, and the session cleanup re-captures it), not an error to raise on.
    def api_call(credentials, target)
      record = auth_record(decoded_state(credentials))
      token = record["access_token"]
      return nil if token.blank?

      profile_arn = record["profile_arn"].presence || discovered_profile_arn(token)
      return nil if profile_arn.blank?

      control_plane_post(token, target, { origin: API_ORIGIN, profileArn: profile_arn },
                         region: region_from(profile_arn))
    end

    # The profile a login without a stored one is scoped to. Only an account with
    # exactly one profile is answered: with several, the CLI makes the user pick, and
    # guessing would read another profile's credits.
    def discovered_profile_arn(token) = discovered_profile(token)&.dig("arn")

    def discovered_profile(token)
      profiles = Array(control_plane_post(token, LIST_PROFILES_TARGET, { origin: API_ORIGIN })&.dig("profiles"))
      profiles = profiles.select { |profile| profile.is_a?(Hash) && profile["arn"].present? }
      return profiles.first if profiles.one?

      Rails.logger.warn("[KiroCliAdapter] no stored profile and #{profiles.size} available, not guessing") if profiles.many?
      nil
    end

    def control_plane_post(token, target, payload, region: DEFAULT_REGION)
      uri = URI(format(API_HOST_TEMPLATE, region: region))
      request = Net::HTTP::Post.new(uri)
      request["Content-Type"] = API_CONTENT_TYPE
      request["X-Amz-Target"] = target
      request["Authorization"] = "Bearer #{token}"
      request.body = payload.to_json

      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 15) do |http|
        http.request(request)
      end

      unless response.is_a?(Net::HTTPSuccess)
        Rails.logger.warn("[KiroCliAdapter] #{target} returned #{response.code}: #{response.body.to_s.truncate(200)}")
        return nil
      end

      JSON.parse(response.body)
    rescue StandardError => e
      Rails.logger.warn("[KiroCliAdapter] #{target} failed: #{e.class}: #{e.message}")
      nil
    end

    # A profile ARN carries the region it belongs to
    # (arn:aws:codewhisperer:us-east-1:...), which is the region its API calls have to
    # go to.
    def region_from(profile_arn)
      part = profile_arn.to_s.split(":")[3]
      part.presence || DEFAULT_REGION
    end

    # What a model costs and what it can take, in one line for the picker. Kiro prices
    # in credit multipliers rather than per-token money.
    # Kiro's V3 agent refuses a plain-HTTP MCP server unless its host is loopback —
    # "host must be 127.0.0.1 or localhost, got `web`", from the CLI's own source — and
    # it refuses it silently: the server simply never appears in the agent's tool list,
    # which is how a session ends up unable to call `finish_session`.
    #
    # Every deployment of this platform serves MCP over internal HTTP
    # (`http://web:4002/action_mcp` in development, `http://mcp.<ns>.svc.cluster.local:4002`
    # in staging and production), so this affects all of them. Rather than terminate TLS
    # on an internal hop, the agent container forwards a loopback port to that address
    # (the watcher's MCP_FORWARD_* support) and the URL written into mcp.json points at
    # the loopback end. Same bytes, same destination, a host Kiro will accept.
    #
    # An HTTPS URL, or one that is already loopback, is passed through untouched.
    def loopback_url(url)
      uri = URI.parse(url.to_s)
      return url unless forwardable_uri?(uri)

      proxied = "#{uri.host}:#{uri.port}" == mcp_forward_target(ContainerRuntime::CallbackUrls.hosted(:mcp_proxy))
      uri.host = LOOPBACK_HOST
      uri.port = proxied ? MCP_PROXY_FORWARD_PORT : MCP_FORWARD_PORT
      uri.to_s
    rescue URI::InvalidURIError
      url
    end

    def forwardable_uri?(uri)
      uri.scheme == "http" && uri.host.present? && !LOOPBACK_HOSTS.include?(uri.host)
    end

    # The upstream the container forwards to, as "host:port", or nil when the session's
    # MCP URL needs no forwarding (a runner session's is its loopback proxy already).
    def mcp_forward_target(mcp_url)
      uri = URI.parse(mcp_url.to_s)
      return nil unless forwardable_uri?(uri)

      "#{uri.host}:#{uri.port || 80}"
    rescue URI::InvalidURIError, NoMethodError
      nil
    end

    def priced_by_telemetry?(terminal_session)
      stat = terminal_session.usage_statistic
      return false if stat.blank?

      Array(stat.events_data).any? { |event| event.is_a?(Hash) && event["source"] == OTEL_EVENT_SOURCE }
    end

    def otlp_credit_events(payload, terminal_session)
      token = terminal_session.route_token
      return [] if token.blank?

      rate = credit_rate

      Array(payload["resourceMetrics"]).flat_map do |resource_metric|
        resource_attrs = resource_metric.dig("resource", "attributes") || []
        next [] unless otlp_attribute(resource_attrs, "terminal_session_token") == token

        Array(resource_metric["scopeMetrics"]).flat_map do |scope_metric|
          Array(scope_metric["metrics"]).flat_map do |metric|
            next [] unless metric["name"] == CREDITS_METRIC

            otlp_credit_data_points(metric).filter_map { |point| otlp_credit_event(point, rate) }
          end
        end
      end
    end

    # Only a monotonic delta sum is safe to add up. Anything else would be a shape the
    # CLI has never sent, and guessing at it is how a cost figure silently doubles.
    def otlp_credit_data_points(metric)
      sum = metric["sum"]
      return [] unless sum.is_a?(Hash)
      return [] unless sum["aggregationTemporality"].to_s.end_with?("DELTA")

      Array(sum["dataPoints"])
    end

    def otlp_credit_event(point, rate)
      credits = (point["asDouble"] || point["asInt"]).to_f
      return nil if credits.zero?

      attrs = point["attributes"] || []
      model = otlp_attribute(attrs, "model")
      timestamp_ns = point["timeUnixNano"]

      {
        # Kiro publishes no token counts, so the only figure here is money. The CLI
        # sends the literal "unknown" when a turn ran on the account default.
        "model" => (model if model.present? && model != "unknown"),
        "timestamp" => timestamp_ns.presence && (timestamp_ns.to_i / 1_000_000).to_s,
        "tokenUsage" => { "totalCents" => (credits * rate * 100).round(6) },
        "creditsUsed" => credits.round(6),
        "creditRateUsd" => rate,
        "kiroSessionId" => otlp_attribute(attrs, "session_id"),
        "requestId" => otlp_attribute(attrs, "request_id"),
        "source" => OTEL_EVENT_SOURCE
      }.compact
    end

    def otlp_attribute(attributes, key)
      entry = Array(attributes).find { |a| a.is_a?(Hash) && a["key"] == key }
      entry&.dig("value", "stringValue")
    end

    def credit_rate = Settings.agents.kiro.credit_usd.to_f

    def price_from_transcripts(terminal_session, artifacts, credential:, usage:)
      transcripts = transcript_credits(terminal_session, artifacts)
      return false if transcripts.empty?

      record_credit_usage(terminal_session, credential, usage,
                          credits: transcripts.sum { |t| t[:credits] },
                          events: transcripts,
                          source: TRANSCRIPT_SOURCE)
      true
    end

    # One entry per Kiro session that recorded a cost: its last `creditSplit`, less what
    # the transcript already held when a restored session started. A total below that
    # means the CLI began counting afresh, so it is all new.
    def transcript_credits(terminal_session, artifacts)
      since = terminal_session.started_at if terminal_session.restored_from_session_id.present?

      artifacts.filter_map do |name, content|
        kiro_session_id = name.to_s[TRANSCRIPT_LOG, 1]
        next if kiro_session_id.nil?

        carried, last = credit_split_readings(content, since)
        next if last.nil?

        carried_total = carried ? carried[:total] : 0.0
        credits = last[:total] >= carried_total ? last[:total] - carried_total : last[:total]
        { credits: credits, kiro_session_id: kiro_session_id, split: last[:split], model: transcript_model(content) }
      end
    end

    # The last `creditSplit` written before `since`, and the last one of all.
    def credit_split_readings(content, since)
      carried = last = nil
      return [ carried, last ] if content.blank?

      content.each_line do |line|
        next unless line.include?(CREDIT_SPLIT_KEY)

        entry = parse_json(line)
        split = credit_split(entry)
        next if split.nil?

        last = { total: split.values.sum.to_f, split: split }
        carried = last if since && written_before?(entry, since)
      end
      [ carried, last ]
    end

    def transcript_model(content)
      content.each_line.reverse_each do |line|
        next unless line.include?(TRANSCRIPT_MODEL_KEY)

        model = parse_json(line).dig("payload", TRANSCRIPT_MODEL_KEY)
        return model.delete_prefix("qdev::").presence if model.is_a?(String)
      end
      nil
    end

    def credit_split(entry)
      payload = entry["payload"] if entry.is_a?(Hash)
      return nil unless payload.is_a?(Hash) && payload["type"] == "session_metadata" && payload["key"] == CREDIT_SPLIT_KEY

      split = payload["value"]
      split if split.is_a?(Hash) && split.any? && split.values.all?(Numeric)
    end

    def written_before?(entry, time)
      Time.iso8601(entry["timestamp"].to_s) < time
    rescue ArgumentError
      false
    end

    # Credits each model call of this session was charged, read from the `/v1/responses`
    # streams the MITM proxy logged. A stream's events repeat the response object, and
    # only the last one carries the final usage, so the last value per response id wins.
    # A line that does not parse is skipped: a damaged log should cost a cost figure,
    # not the session.
    def response_credits(mitm_log)
      return [] if mitm_log.blank?

      calls = {}
      mitm_log.each_line do |line|
        next unless line.include?(RESPONSE_CREDITS_KEY)

        entry = parse_json(line)
        next unless entry.is_a?(Hash) && entry["direction"] == "response" && entry["path"].to_s.end_with?("/v1/responses")

        sse_responses(entry["body"].to_s).each do |response|
          credits = response.dig("usage", RESPONSE_CREDITS_KEY, "value")
          next unless credits.is_a?(Numeric) && response["id"].present?

          calls[response["id"]] = { credits: credits.to_f, status: response["status"], model: response["model"].presence,
                                    response_id: response["id"] }
        end
      end
      calls.values.reject { |call| call[:credits].zero? }
    end

    def sse_responses(body)
      body.each_line.filter_map do |line|
        next unless line.start_with?("data: ")

        event = parse_json(line.delete_prefix("data: "))
        response = event["response"] if event.is_a?(Hash)
        response if response.is_a?(Hash)
      end
    end

    # Credits the CLI itself reported for this session, one entry per prompt turn.
    #
    # The turns are posted to `/agents/activity` as they happen and the MITM proxy logs
    # each request as a JSON line; the payload is a batch of activities, of which
    # `usageSummary` is the one that carries money. Anything unparseable is skipped
    # rather than raised on — a truncated or rotated log should cost a cost figure, not
    # the session.
    def turn_summaries(mitm_log)
      return [] if mitm_log.blank?

      mitm_log.each_line.flat_map { |line| activity_usage_summaries(line) }
    end

    def activity_usage_summaries(line)
      return [] unless line.include?(USAGE_SUMMARY_ACTIVITY)

      payload = parse_json(parse_json(line)["body"].to_s)
      Array(payload["payload"]).filter_map do |activity|
        next unless activity.is_a?(Hash) && activity["activityType"] == USAGE_SUMMARY_ACTIVITY

        summaries = Array(activity.dig("content", "promptTurnSummaries"))
        credits = summaries.sum { |s| s["usage"].to_f }
        next if credits.zero?

        {
          credits: credits,
          status: activity.dig("content", "status"),
          elapsed_ms: activity.dig("content", "elapsedTime"),
          tools: summaries.flat_map { |s| Array(s["usedTools"]) }.uniq
        }
      end
    end

    # One shape for both sources, so a session priced either way reads the same.
    def record_credit_usage(terminal_session, credential, usage, credits:, events:, source:)
      rate = credit_rate
      cents = credits * rate * 100

      stat = terminal_session.usage_statistic || terminal_session.build_usage_statistic
      stat.assign_attributes(
        # Kiro publishes no token counts outside headless stream-json.
        input_tokens: 0, output_tokens: 0, cache_write_tokens: 0, cache_read_tokens: 0,
        total_cents_precise: cents,
        cost_cents: cents.ceil,
        # There are no per-model counts to break the cost down by — Kiro bills one
        # credit pool — so this records which model the session ran on, which is what
        # the session page's "Models" card is for.
        models: session_models(terminal_session, credential, events),
        source: "kiro_credits",
        events_count: [ events.size, 1 ].max,
        events_data: credit_events_data(credits, rate, usage, events, source)
      )
      stat.save!

      Rails.logger.info(
        "[KiroCliAdapter] session #{terminal_session.id}: #{credits.round(4)} credits " \
        "via #{source} => #{cents.round(4)} cents"
      )
    end

    def credit_events_data(credits, rate, usage, events, source)
      return [ credit_event(credits, rate, usage, source) ] if events.empty?

      events.map do |event|
        credit_event(event[:credits], rate, usage, source).merge(
          "status" => event[:status], "elapsedMs" => event[:elapsed_ms], "usedTools" => event[:tools],
          "model" => event[:model], "responseId" => event[:response_id],
          "kiroSessionId" => event[:kiro_session_id], "creditSplit" => event[:split]
        ).compact
      end
    end

    def credit_event(credits, rate, usage, source)
      {
        "creditsUsed" => credits.round(6),
        "creditRateUsd" => rate,
        "planLimitCredits" => usage&.dig(:limit),
        "plan" => usage&.dig(:plan),
        "source" => source
      }.compact
    end

    # What the session actually ran on: its own request if it made one, else the model
    # pinned on the credential — the same order AgentSessionStrategy#resolve_model uses
    # to build the launch command — else the model its calls name. A session that pins
    # nothing runs on the account's default, `auto` unless changed: Kiro routes each
    # call itself and names no other model, not in the response, the transcript or its
    # server log.
    def session_models(terminal_session, credential, events)
      pinned = terminal_session.requested_model.presence || credential&.default_model.presence
      return [ pinned ] if pinned

      events.filter_map { |event| event[:model] }.uniq - [ AUXILIARY_MODEL ]
    end

    # The CLI answers in snake_case and the API in camelCase, for the same fields.
    def model_id_of(model)    = (model["model_id"] || model["modelId"]).presence
    def model_name_of(model)  = (model["model_name"] || model["modelName"]).presence
    def rate_multiplier_of(model) = model["rate_multiplier"] || model["rateMultiplier"]
    def rate_unit_of(model)   = model["rate_unit"] || model["rateUnit"]

    # Context window: a number from the CLI, a nested limits object from the API.
    def context_window_of(model)
      model["context_window_tokens"] || model.dig("tokenLimits", "maxInputTokens")
    end

    # The API lists the request fields a model takes beyond the prompt as a JSON schema;
    # an effort is the `effort` enum in it (`output_config.effort` for the Claude models,
    # `reasoning.effort` for GPT and Grok). A model with no such schema takes none.
    def catalogue_effort_levels(model)
      schema = model["additionalModelRequestFieldsSchema"]
      return [] unless schema.is_a?(Hash)

      Array(schema_effort_enum(schema))
    end

    def schema_effort_enum(node)
      return nil unless node.is_a?(Hash)
      return node.dig("effort", "enum") if node.dig("effort", "enum").is_a?(Array)

      node.each_value.lazy.filter_map { |child| schema_effort_enum(child) }.first
    end

    def model_entry(model)
      return nil unless model.is_a?(Hash)

      id = model_id_of(model)
      return nil if id.blank?

      { model_id: id, display_name: model_name_of(model) || id, description: model_description(model) }
    end

    def model_description(model)
      parts = []
      multiplier = rate_multiplier_of(model)
      parts << "#{multiplier}x #{(rate_unit_of(model) || 'credit').downcase}s" if multiplier.present?
      context = context_window_of(model)
      parts << "#{context} input tokens" if context.present?
      parts << model["description"] if model["description"].present?
      parts.join(" · ").truncate(120)
    end

    # The CREDIT row of a GetUsageLimits body. The `…WithPrecision` fields are the real
    # numbers; their plain counterparts are rounded to whole credits and read 0 for a
    # session that spent less than one.
    def credit_breakdown(body)
      breakdown = Array(body["usageBreakdownList"]).find { |b| b["resourceType"] == CREDIT_RESOURCE_TYPE }
      return nil if breakdown.blank?

      {
        used: (breakdown["currentUsageWithPrecision"] || breakdown["currentUsage"]).to_f,
        limit: (breakdown["usageLimitWithPrecision"] || breakdown["usageLimit"]).to_f,
        rate_usd: breakdown["overageRate"].to_f,
        plan: body.dig("subscriptionInfo", "subscriptionTitle")
      }
    end

    def credit_window(usage, body)
      {
        key: "kiro_credits",
        utilization: usage[:limit].positive? ? (usage[:used] / usage[:limit] * 100).round(2) : 0.0,
        resets_at: epoch_to_iso(body["nextDateReset"]),
        used: usage[:used].round(2),
        limit: usage[:limit].round(2),
        unit: "credits",
        plan: usage[:plan]
      }.compact
    end

    # Pay-as-you-go on top of the plan. Kiro reports it as OverageConfiguration, and an
    # account with it switched off still carries a cap — reporting that as a live limit
    # would read as headroom the user does not have.
    def overage_usage(body)
      return nil unless body.dig("overageConfiguration", "overageStatus") == "ENABLED"

      breakdown = Array(body["usageBreakdownList"]).find { |b| b["resourceType"] == CREDIT_RESOURCE_TYPE }
      return nil if breakdown.blank?

      cap = (breakdown["overageCapWithPrecision"] || breakdown["overageCap"]).to_f
      used = (breakdown["currentOveragesWithPrecision"] || breakdown["currentOverages"]).to_f

      {
        enabled: true,
        utilization: cap.positive? ? (used / cap * 100).round(2) : nil,
        monthly_limit: cap,
        used_credits: used.round(2)
      }
    end

    # Kiro sends reset times as a float epoch.
    def epoch_to_iso(value)
      return nil if value.blank?

      Time.at(value.to_f).utc.iso8601
    rescue StandardError
      nil
    end

    def sqlite_blob?(content)
      return false if content.blank?

      content.to_s.dup.force_encoding(Encoding::BINARY)
             .start_with?(SQLITE_MAGIC.dup.force_encoding(Encoding::BINARY))
    end

    # Same test the watcher runs in the container, on the same bytes, read out of
    # AUTH_MARKERS so the two cannot drift.
    def contains_auth_markers?(content)
      binary = content.to_s.dup.force_encoding(Encoding::BINARY)

      AUTH_MARKERS.all? do |key|
        binary.include?(key.delete_prefix("__contains__:").dup.force_encoding(Encoding::BINARY))
      end
    end

    def decoded_state(credentials)
      blob = credentials.is_a?(Hash) ? credentials["state_b64"] : nil
      return nil if blob.blank?

      Base64.strict_decode64(blob)
    rescue ArgumentError => e
      Rails.logger.warn("[KiroCliAdapter] stored state is not valid base64: #{e.message}")
      nil
    end
  end
end
