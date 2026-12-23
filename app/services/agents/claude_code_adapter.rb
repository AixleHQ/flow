# frozen_string_literal: true

module Agents
  # Claude Code adapter for credential handling
  # Config: ~/.claude.json
  # Docs: https://docs.anthropic.com/claude-code
  class ClaudeCodeAdapter < BaseAdapter
    CONFIG_VERSION = "2.1.14"
    METRIC_TOKENS_NAME = "claude_code.token.usage"
    METRIC_COST_NAME = "claude_code.cost.usage"
    LEGACY_METRIC_NAMES = {
      "terminal.session.tokens" => METRIC_TOKENS_NAME,
      "terminal.session.cost" => METRIC_COST_NAME
    }.freeze

    def self.default_config_paths
      [ "~/.claude/settings.json", "CLAUDE.md" ]
    end

    def config_path
      "#{home_dir}/.claude.json"
    end

    def auth_file_paths
      [
        "#{home_dir}/.claude.json",
        "#{home_dir}/.claude/.credentials.json",
        # Bedrock writes no token anywhere — the wizard records the choice here instead, so
        # this is the only file that can tell us a Bedrock login finished.
        "#{home_dir}/.claude/settings.json",
        platform_credentials_path,
        platform_config_path
      ]
    end

    # == Claude Platform login ==
    #
    # The CLI's Claude Platform (Console) login no longer mints a primaryApiKey. It writes the
    # Anthropic profile the SDKs share: a user-OAuth token pair in credentials/<profile>.json,
    # and the organization, workspace and OAuth client in configs/<profile>.json. The CLI
    # needs both — with the credentials file alone `claude auth status` reports logged out
    # (measured on 2.1.281).
    PLATFORM_OAUTH_KEY = "platformOauth"
    PLATFORM_PROFILE_KEY = "platformProfile"
    PLATFORM_PROFILE_DIR = ".config/anthropic"
    PLATFORM_PROFILE_NAME = "default"
    # The CLI's own client for this login, as written into configs/default.json.
    PLATFORM_OAUTH_CLIENT_ID = "41077d10-94b8-4194-be48-d251e9eb21b4"
    # Where the CLI refreshes this login: the API host, JSON body, oauth beta header — not the
    # form-encoded platform.claude.com endpoint the claude.ai login uses. Fixed here rather
    # than read from the profile's base_url, so a refresh token never goes to a host a
    # container wrote down.
    PLATFORM_OAUTH_TOKEN_URL = "https://api.anthropic.com/v1/oauth/token"
    PLATFORM_TOKEN_FIELDS = %w[access_token refresh_token expires_at scope].freeze

    def platform_credentials_path
      "#{home_dir}/#{PLATFORM_PROFILE_DIR}/credentials/#{PLATFORM_PROFILE_NAME}.json"
    end

    def platform_config_path
      "#{home_dir}/#{PLATFORM_PROFILE_DIR}/configs/#{PLATFORM_PROFILE_NAME}.json"
    end

    # The CLI will not load a credentials file other users can read ("Credentials file at …
    # is group/world-readable").
    def private_file_paths = [ platform_credentials_path, platform_config_path ]

    # primaryApiKey lands in .claude.json (legacy API key path), claudeAiOauth in
    # .claude/.credentials.json (claude.ai), a Claude Platform login in ~/.config/anthropic.
    def auth_watch_path
      auth_file_paths.join(",")
    end

    # Claude refuses --dangerously-skip-permissions as root, so its image runs a
    # non-root user and gives it sudo for installing packages.
    def privilege_escalation?
      true
    end

    def home_dir
      "/home/claude"
    end

    # `~/.claude/projects/<escaped-cwd>/<session-id>.jsonl` is Claude Code's own transcript:
    # every turn, every tool call and every result, as structured JSON. It is the only
    # artifact that answers "what did this agent actually do" — terminal_output.log is the
    # raw ANSI redraw stream, in which a tool call is not legible at all, and the run that
    # prompted this (session 16880, 2026-09-17: a step that reported COMPLETED after
    # 85 seconds of doing nothing) left no other evidence to read.
    #
    # The glob is how it has to be declared: the basename is the CLI's own session id, and
    # the directory is the working directory with its slashes escaped. That basename is
    # also what correlates this row with the vendor's telemetry, so it is kept as the
    # SessionLog name.
    def session_log_paths
      super + [ "/var/log/mitm/http.log", "#{home_dir}/.claude/projects/*/*.jsonl" ]
    end

    # Built-in Claude Code tools (always allowed). DesignSync is an aixle-provided
    # tool that must be allow-listed so it runs without a prompt.
    BUILTIN_TOOLS = %w[Task Bash Glob Grep LS Read Edit MultiEdit Write WebFetch WebSearch DesignSync].freeze

    def allowed_tools(mcp_server_names = [])
      mcp_permissions = mcp_server_names.map { |name| "mcp__#{name}" }
      BUILTIN_TOOLS + mcp_permissions
    end

    # Keys that indicate auth is complete (watcher uses dot-notation for nested).
    # Real-token sources, depending on login method:
    #   - primaryApiKey                — ~/.claude.json, the Console API key older CLIs minted
    #   - claudeAiOauth.accessToken    — ~/.claude/.credentials.json after claude.ai (OAuth)
    #   - access_token                 — ~/.config/anthropic/credentials/default.json (Claude Platform)
    # We wait specifically for these because oauthAccount alone is just metadata
    # and lands before the token, causing a race.
    # The watcher checks these against every watched path, any-match, so the Bedrock marker
    # simply becomes another way to be finished. No watcher change needed.
    def auth_required_keys
      %w[primaryApiKey claudeAiOauth.accessToken access_token env.CLAUDE_CODE_USE_BEDROCK]
    end

    def auth_complete?(config_content)
      config = parse_json(config_content)
      config["primaryApiKey"].present? ||
        config.dig("claudeAiOauth", "accessToken").present? ||
        platform_credentials_file?(config) ||
        # Bedrock produces no token to wait for. The wizard writing this marker into
        # settings.json is the completion signal.
        config.dig("env", "CLAUDE_CODE_USE_BEDROCK").present?
    end

    # /design-login layers a `designOauth` block onto an EXISTING Claude login. It is
    # the one "design" concept in the codebase — the AgentAuthStrategy is generic and
    # only sees an opaque `kind`; everything design-specific lives in these overrides.
    DESIGN_KIND = "design"

    # Follow the browser terminal, which reports the app's light/dark theme
    # (LiveTerminal.tsx); a fixed theme stays dark on a light terminal. Set for the
    # login container too, so its terminal starts in the right colours.
    THEME_SETTINGS = { "theme" => "auto" }.freeze

    # The wizard runs credential_process during Bedrock verification and the helper waits
    # up to 100s for a connection; Claude Code's 60s default would cut it off. Never seed
    # CLAUDE_CODE_USE_BEDROCK here: it is the auth-complete marker.
    def auth_setup_files
      settings = THEME_SETTINGS.merge(
        "env" => { "CLAUDE_CODE_AWS_CHAIN_RESOLVE_TIMEOUT_MS" => BEDROCK_CHAIN_RESOLVE_TIMEOUT_MS.to_s }
      )
      {
        "#{home_dir}/.claude/settings.json" => settings.to_json,
        "#{home_dir}/.claude.json" => LOGIN_STATE.to_json
      }
    end

    # Without these the first-run wizard opens on a theme picker, ignoring the seeded
    # theme, and then a folder-trust question that defaults to "No, exit". The auto-mode
    # notice puts a documentation link above the sign-in link the user has to click.
    LOGIN_STATE = {
      "hasCompletedOnboarding" => true,
      "hasSeenAutoDefaultNotice" => true,
      "projects" => { "/workspace" => { "hasTrustDialogAccepted" => true } }
    }.freeze

    # Seed the user's existing base login (minus any designOauth) so the CLI starts
    # authenticated; the session then only adds the fresh designOauth block. Stripping
    # designOauth matters on RECONNECT — otherwise the token the watcher waits for is
    # present from the start and completes instantly.
    def auth_setup_files_for(kind, current_config = nil)
      return config_files((current_config || {}).except("designOauth")) if kind == DESIGN_KIND

      # Seed the platform's AWS profile into the auth container so Claude Code's own
      # Bedrock wizard lists it. The helper it points at has no connection yet — and the
      # wizard EXECUTES credential_process during verification, so the helper reporting
      # "not connected" is precisely how we learn the user chose Bedrock inside the TUI,
      # before anything is written to disk.
      super.merge(aws_config_file(AUTH_SEED_BEDROCK))
    end

    # Wait for the design block specifically (the base token is injected up-front).
    def auth_required_keys_for(kind)
      kind == DESIGN_KIND ? %w[designOauth.accessToken] : super
    end

    def auth_complete_for?(kind, config_content)
      return super unless kind == DESIGN_KIND

      parse_json(config_content).dig("designOauth", "accessToken").present?
    end

    # Launch the CLI already on its sign-in screen (the prompt is passed on the command
    # line as ONE command, so there's no delay before it appears). Sent after the setup
    # files are written: started by the entrypoint, `claude` can win the race against
    # LOGIN_STATE and show the first-run wizard. For design the CLI is already logged in
    # via the seeded creds; the user just approves in the browser.
    def auth_launch_commands_for(kind)
      [ kind == DESIGN_KIND ? "claude /design-login" : "claude /login" ]
    end

    # Design only ADDS the freshly-minted designOauth to the existing credential. It
    # must NOT re-capture the base from the container: the base was injected there, and
    # a full re-scrape would resurrect a stale base login (e.g. an old claudeAiOauth)
    # next to the real one → Claude's "Both claude.ai and /login managed key set".
    def reconcile_captured_credentials(kind, current, captured)
      if kind == DESIGN_KIND
        design = captured[DESIGN_KEY]
        return current || {} unless design.is_a?(Hash) && design["accessToken"].present?

        return (current || {}).merge(DESIGN_KEY => design)
      end

      current ||= {}

      # A cloud connection is NOT scraped from the container — the connect flow stored it
      # server-side. The default behaviour here is a full replace, which would destroy it
      # (refresh token included) the moment an auth session completed. So merge the stored
      # block forward, folding in whatever non-secret config the wizard chose.
      merged_block = merge_bedrock_blocks(current[BEDROCK_KEY], captured[BEDROCK_KEY])

      result = captured.except(BEDROCK_KEY)
      result[BEDROCK_KEY] = merged_block if merged_block.present?

      # Carry the design token across a login it had nothing to do with.
      stored_design = current[DESIGN_KEY]
      result[DESIGN_KEY] = stored_design if stored_design.present? && result[DESIGN_KEY].blank?

      keep_single_inference(result, chosen_inference(captured) || chosen_inference(current))
    end

    # An auth session is the only place a base actually changes, so it is the only place the
    # other inference credentials are dropped. A working session's read-back must never do
    # this: nothing was chosen there, and the container legitimately lacks whatever the
    # active provider does not render.
    def keep_single_inference(config, active)
      return config if active.blank?

      dropped = INFERENCE_KEYS - [ active ]
      dropped << PLATFORM_PROFILE_KEY unless active == PLATFORM_OAUTH_KEY
      config.except(*dropped)
    end

    # What the given config says inference runs on. A Bedrock block means Claude Code's own
    # wizard wrote CLAUDE_CODE_USE_BEDROCK, which beats any Anthropic-side token.
    def chosen_inference(config)
      return nil if config.blank?
      return BEDROCK_KEY if config[BEDROCK_KEY].present?
      return "claudeAiOauth" if config.dig("claudeAiOauth", "accessToken").present?
      return PLATFORM_OAUTH_KEY if config.dig(PLATFORM_OAUTH_KEY, "accessToken").present?
      return "primaryApiKey" if config["primaryApiKey"].present?

      nil
    end

    def merge_bedrock_blocks(stored, from_wizard)
      return stored if from_wizard.blank?
      return from_wizard if stored.blank?

      # The wizard's values win for what it actually decided; everything it knows nothing
      # about (identity_center, role, credential_process) survives untouched.
      merged = stored.merge(from_wizard.except("models"))
      models = (stored["models"] || {}).merge(from_wizard["models"] || {})
      merged["models"] = models if models.present?
      merged
    end

    # Soonest OAuth-token expiry (epoch ms) across all present blocks
    # (claudeAiOauth + designOauth), or nil if none carry one. Used to (a) populate
    # agent_credentials.expires_at and (b) drive the proactive-refresh sweep so we
    # fire when whichever block expires first is near expiry.
    def token_expires_at(credentials)
      OAUTH_BLOCKS.filter_map { |b| credentials.dig(b, "expiresAt") }.map(&:to_i).min
    end

    # claude.ai OAuth: 8 hours, measured across production rows (expires_in 28800), and
    # the refresh rotates — every container we handed the blob to holds the same
    # single-use grant. A credential authenticating by primaryApiKey or Bedrock carries no
    # expiry at all, which #token_expires_at reports as nil.
    def credential_lifecycle
      { expiry: :token, refresh: :server, rotation: :rotating, nominal_ttl: 8.hours }.freeze
    end

    # Only the base login gates a launch. An expired designOauth is an add-on the CLI
    # runs fine without, and a credential authenticating by primaryApiKey or Bedrock
    # carries no base expiry at all — both read as nil here, never as "expired".
    def base_token_expires_at(credentials)
      exp = BASE_OAUTH_BLOCKS.filter_map { |b| credentials.dig(b, "expiresAt") }.map(&:to_i).min.to_i
      exp.positive? ? exp : nil
    end

    # Claude stores independently-rotating OAuth blocks: a base login (claudeAiOauth or
    # platformOauth) and designOauth (/design-login). Merge each block on its own expiry so
    # that (a) adding designOauth isn't skipped just because the base didn't change, and
    # (b) a session without design access never wipes a stored designOauth.
    OAUTH_BLOCKS = %w[claudeAiOauth platformOauth designOauth].freeze
    # The base login. Every other block is an add-on layered onto it, so only this
    # one going bad makes the whole credential unusable.
    BASE_OAUTH_BLOCK = "claudeAiOauth"
    BASE_OAUTH_BLOCKS = [ BASE_OAUTH_BLOCK, PLATFORM_OAUTH_KEY ].freeze

    # Proactive server-side token refresh (Temporal sweep).
    REFRESH_MARGIN_MS = 15 * 60 * 1000 # refresh a block if it expires within 15 min (or already expired)
    OAUTH_TOKEN_URL   = "https://platform.claude.com/v1/oauth/token"
    # Base (claude.ai) login client_id. Prefer Settings; fall back to the known public client id.
    BASE_OAUTH_CLIENT_ID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    # A session container reports its OAuth login files and nothing else. settings.json
    # (where ANTHROPIC_BASE_URL or a Bedrock bearer token would go), .claude.json
    # (primaryApiKey) and the platform profile's config are never written back from a
    # running session. The report is how a refused login is noticed (#refused_login?);
    # a rotation in it is not taken (BaseAdapter#same_credential_identity?).
    def rotatable_credential_keys = OAUTH_BLOCKS

    def writeback_file_paths = [ "#{home_dir}/.claude/.credentials.json", platform_credentials_path ]

    # The claude.ai and design logins refresh on platform.claude.com, a Claude Platform login
    # on the API host (PLATFORM_OAUTH_TOKEN_URL).
    def refresh_broker_endpoints = [ URI(OAUTH_TOKEN_URL), URI(PLATFORM_OAUTH_TOKEN_URL) ].map { |uri| "#{uri.host}#{uri.path}" }

    def refresh_tokens(credentials)
      OAUTH_BLOCKS.each_with_object({}) do |block, tokens|
        token = credentials.dig(block, "refreshToken")
        tokens[block] = token if token.present?
      end
    end

    def token_response(block)
      return nil unless block.is_a?(Hash) && block["accessToken"].present? && block["refreshToken"].present?

      expires_in = ((block["expiresAt"].to_i - (Time.current.to_f * 1000)) / 1000).floor
      {
        "token_type" => "Bearer",
        "access_token" => block["accessToken"],
        "refresh_token" => block["refreshToken"],
        "expires_in" => expires_in,
        "scope" => Array(block["scopes"]).join(" ").presence
      }.compact
    end

    # The banners Claude Code 2.1.281 prints once its own 401 recovery has failed, read from
    # the binary: "Login expired · Please run /login", "OAuth token revoked · Please run /login",
    # "Not logged in · Please run /login" and "Please run /login · API Error: 401 …". 2.1.318
    # adds "Login reached its time limit · Please run /login" for a grant the server refuses
    # with "Refresh token expired".
    AUTH_BANNER = %r{(?:Login expired|OAuth token revoked|Not logged in|Login reached its time limit) · Please run /login|Please run /login · API Error}

    def auth_banner_pattern = AUTH_BANNER

    # Claude Code 2.1.334 under `-p` (a chat session) for a login it could not renew, and for
    # an access token the API refused.
    CHAT_AUTH_ERROR = /Failed to authenticate[.:] (?:OAuth session expired and could not be refreshed|API Error: 401)/

    def chat_auth_error_pattern = Regexp.union(AUTH_BANNER, CHAT_AUTH_ERROR)

    def base_refresh_blocks = BASE_OAUTH_BLOCKS

    # Claude Code 2.1.281 blanks a block whose refresh was refused (accessToken "",
    # refreshToken "", expiresAt 0) and then prints "Login expired".
    def refused_login?(captured)
      BASE_OAUTH_BLOCKS.any? do |block|
        captured[block].is_a?(Hash) && captured[block].key?("accessToken") && captured[block]["accessToken"].blank?
      end
    end

    def merge_refreshed_credentials(current, incoming)
      merged = current.merge(incoming) # incoming wins for scalar keys (userID, oauthAccount, primaryApiKey, ...)
      OAUTH_BLOCKS.each do |block|
        picked = freshest_oauth_block(current[block], incoming[block])
        if picked.present?
          merged[block] = picked
        else
          merged.delete(block)
        end
      end

      # The cloud connection must never be treated as a scalar. The container only ever sees
      # the rendered half of it (region, profile, model pins) — the Identity Center
      # registration and tokens live server-side and are absent from anything scraped back
      # out. Letting incoming win wholesale destroys them, refresh token included.
      cloud = merge_bedrock_blocks(current[BEDROCK_KEY], incoming[BEDROCK_KEY])
      if cloud.present?
        merged[BEDROCK_KEY] = cloud
      else
        merged.delete(BEDROCK_KEY)
      end

      merged
    end

    # Proactively refresh any OAuth block within the refresh margin, server-side.
    # Each block (claudeAiOauth base login + designOauth) rotates independently, so
    # we refresh only the blocks that are near expiry and persist under a row lock
    # via merge_refreshed_credentials + from_artifacts so a concurrent live session's
    # cleanup can't clobber the rotated token. Runs under the refresh lease
    # (BaseAdapter#refresh!).
    # @param credential [AgentCredential]
    # @return [Hash] { status: :refreshed | :not_needed | :error, detail: String | nil,
    #   permanent: Boolean, add_on_only: Boolean, sign_in_required: Boolean,
    #   persisted: Boolean } — `permanent`
    #   is true only when the BASE login is the block the server rejected; a dead add-on
    #   (designOauth) leaves the credential usable. `add_on_only` is true when no base
    #   block failed, however the add-on did. `sign_in_required` is true when any
    #   block was rejected (AgentCredential.sign_in_required?).
    # @param margin_ms [Integer] refresh a block expiring within this many ms. The sweep
    #   uses the default; a session launch passes its own, larger, threshold so the
    #   container starts with a token that outlives the session.
    def perform_refresh!(credential, margin_ms: nil, blocks: OAUTH_BLOCKS)
      margin_ms ||= REFRESH_MARGIN_MS
      current = credential.config_data
      now_ms  = (Time.current.to_f * 1000).to_i
      refreshed_blocks = {}
      rejected = {}
      error = nil
      base_failed = false

      (OAUTH_BLOCKS & blocks).each do |block_name|
        block = current[block_name]
        next unless block.is_a?(Hash) && block["refreshToken"].present?

        exp = block["expiresAt"].to_i
        # refresh if expired or within the margin
        next unless exp.positive? && (exp - now_ms) <= margin_ms

        client_id = oauth_client_id(block_name, block, current)
        new_block = request_oauth_refresh(client_id: client_id, refresh_token: block["refreshToken"],
                                          previous: block, now_ms: now_ms,
                                          block_name: block_name, credential_id: credential.id)
        if new_block == :invalid_grant
          rejected[block_name] = block["refreshToken"]
        elsif new_block
          refreshed_blocks[block_name] = new_block
          # A success leaves the only trace of which grant replaced which: without it a
          # grant that later turns up dead (a session's 401 + a rejected refresh) cannot
          # be told apart from one that aged out, because only failures were ever logged.
          Rails.logger.info("[ClaudeCodeAdapter] Token refreshed (#{refresh_context(block_name, credential.id, block, now_ms)} " \
                            "newExpiresAt=#{Time.zone.at(new_block['expiresAt'].to_i / 1000.0).utc.iso8601} " \
                            "rotated=#{new_block['refreshToken'] != block['refreshToken']})")
        else
          error ||= "#{block_name} refresh failed"
          base_failed ||= BASE_OAUTH_BLOCKS.include?(block_name)
        end
      end

      invalidated_blocks = {}
      written = false
      if refreshed_blocks.any? || rejected.any?
        credential.with_lock do
          fresh = credential.config_data
          # An invalid_grant is a verdict on the refresh token we sent. A block that
          # now carries another one was rotated meanwhile (a container wrote its own
          # rotation back), and wiping it would destroy the login that won.
          #
          # A rejected block keeps no token material: accessToken so config_files does
          # not write a stale token into the next container (DesignSync or base
          # inference would fail with an opaque 401), and refreshToken + expiresAt so
          # the sweep stops retrying a grant the server will never honour again. The
          # block itself stays so the UI still offers "Reconnect Design".
          rejected.each do |block_name, sent|
            stored = fresh[block_name]
            next unless stored.is_a?(Hash) && stored["refreshToken"] == sent

            invalidated_blocks[block_name] = stored.except("accessToken", "refreshToken", "expiresAt")
          end
          incoming = fresh.merge(refreshed_blocks).merge(invalidated_blocks)
          merged   = merge_refreshed_credentials(fresh, incoming)
          # Invalidated blocks must bypass the freshest-token guard: the cleared block
          # has no expiresAt and would lose to the stored stale one.
          invalidated_blocks.each_key { |k| merged[k] = incoming[k] }
          if merged != fresh
            AgentCredential.from_artifacts(credential.user_id, credential.company_id, "claude_code", merged,
                                          owner: credential.owner_attributes)
            written = true
          end
        end
      end
      invalidated_blocks.each_key { |block_name| error ||= "#{block_name} invalid_grant — reconnection required" }

      # Only a rejected BASE login makes the credential unusable, and only that may
      # flip it to `error`: a session runs on the base login alone, so a dead
      # designOauth must not take the user's whole Claude login down with it.
      permanent = invalidated_blocks.keys.intersect?(BASE_OAUTH_BLOCKS)
      base_failed ||= permanent

      return { status: :not_needed, detail: nil, permanent: false, persisted: written } if refreshed_blocks.empty? && invalidated_blocks.empty? && error.nil?
      # A rejected base login is a failure even when an add-on block rotated fine in
      # the same pass — reporting :refreshed there would clear the error the user
      # has to act on.
      if error && (permanent || refreshed_blocks.empty?)
        return { status: :error, detail: error, permanent: permanent, add_on_only: !base_failed,
                 sign_in_required: invalidated_blocks.any?, persisted: written }
      end

      # partial failure (add-on block failed, base rotated) still counts as refreshed
      { status: :refreshed, detail: error, permanent: false, persisted: written }
    end

    # Extract only the credentials we need to persist
    def extract_credentials(config_content)
      config = parse_json(config_content)
      return { PLATFORM_OAUTH_KEY => platform_oauth_block(config) } if platform_credentials_file?(config)
      return { PLATFORM_PROFILE_KEY => config } if platform_config_file?(config)

      config.slice(
        "oauthAccount",          # OAuth account metadata (.claude.json)
        "primaryApiKey",         # API key (.claude.json, platform.claude.com path)
        "customApiKeyResponses", # approved/rejected API keys (.claude.json)
        "userID",                # user identifier (.claude.json)
        "claudeAiOauth",         # OAuth tokens (.claude/.credentials.json, claude.ai path)
        "designOauth"            # design tokens from /design-login (.credentials.json): user:design:read/write
      ).compact
    end

    # Generate ~/.claude.json content. Excludes claudeAiOauth + designOauth
    # (both live in .credentials.json, never in .claude.json), the platform profile
    # (~/.config/anthropic) and the Bedrock connection: Claude Code takes Bedrock
    # from settings.json env and its keys from the credential_process helper, while
    # the stored block holds the Identity Center registration secret and refresh
    # token — login material that must never enter a container.
    def generate_config(credentials, workflow_config = {})
      {
        # Credentials from database (API-key path fields, OAuth account metadata, userID, etc.)
        **credentials.except("claudeAiOauth", "designOauth", PLATFORM_OAUTH_KEY, PLATFORM_PROFILE_KEY, BEDROCK_KEY),

        # Fixed values (skip onboarding, etc.)
        "installMethod" => "global",
        "hasCompletedOnboarding" => true,
        "lastOnboardingVersion" => CONFIG_VERSION,
        "numStartups" => 1,
        "effortCalloutV2Dismissed" => true,
        # Suppresses the "Make auto mode your default permission mode?" nudge, which
        # Claude Code offers whenever settings.json pins a defaultMode other than "auto"
        # (ours is always bypassPermissions — see PERMISSION_DEFAULT_MODE). In an
        # interactive container session the nudge steals the first keystrokes; the flag
        # is what Claude Code itself writes once the nudge has been answered.
        "hasSeenAutoDefaultNudge" => true,
        # Suppresses the "You've spent $5 on the Anthropic API this session." notice that
        # an API-billed session gets once it crosses $5. It waits for a keypress, so an
        # automatic session went silent until the no-output watchdog killed it (runs
        # 3390 and 5341, both after finishing their work). Claude Code writes this flag
        # itself once the notice is answered.
        "hasAcknowledgedCostThreshold" => true,

        # Project config (generated based on workflow)
        "projects" => generate_projects_config(workflow_config)
      }
    end

    # Override to write multiple config files. The set depends on which auth path
    # the user used: claude.ai OAuth credentials live in a separate file.
    def config_files(credentials, workflow_config = {})
      mcp_names = workflow_config[:enabled_mcp_servers] || []
      model = workflow_config[:model]
      bedrock = bedrock_block(credentials)
      # Render only the credential inference actually runs on. Handing the container a second
      # one produces Claude Code's "Both claude.ai and /login managed key set" state, and
      # makes it unknowable from the outside which credential a request used.
      credentials = keep_single_inference(credentials, chosen_inference(credentials))
      files = {
        # Main config (includes primaryApiKey for API-key path users)
        config_path => generate_config(credentials, workflow_config).to_json,
        # Settings with permissions and optional model override
        "#{home_dir}/.claude/settings.json" =>
          generate_settings(mcp_names, model: model, bedrock: bedrock, mode: workflow_config[:mode]).to_json
      }
      files.merge!(aws_config_file(bedrock, aws_oidc_config: workflow_config[:aws_oidc_config])) if bedrock

      files.merge!(credential_files(credentials))

      files
    end

    def writes_aws_config?(credentials)
      bedrock = bedrock_block(credentials)
      bedrock.present? && aws_config_file(bedrock).any?
    end

    def sets_aws_env?(credentials) = bedrock_block(credentials).present?

    # Only the token files: where the rotating tokens live, and the ones a mid-session
    # delivery may replace. .claude.json holds the API-key path and the per-project
    # configuration, which a delivery has no workflow_config to re-render.
    #
    # .credentials.json carries the claude.ai OAuth token and, if the user has run
    # /design-login, the separate designOauth token (user:design:read/write) — both in one
    # file, mirroring Claude Code's own layout. A Claude Platform login is the profile pair
    # under ~/.config/anthropic instead.
    def credential_files(credentials)
      files = {}
      creds_file = {}
      oauth = credentials["claudeAiOauth"]
      creds_file["claudeAiOauth"] = with_subscription_type(oauth, credentials["oauthAccount"]) if oauth.is_a?(Hash) && oauth["accessToken"].present?
      design = credentials["designOauth"]
      creds_file["designOauth"] = design if design.is_a?(Hash) && design["accessToken"].present?
      files["#{home_dir}/.claude/.credentials.json"] = creds_file.to_json if creds_file.any?

      platform = credentials[PLATFORM_OAUTH_KEY]
      if platform.is_a?(Hash) && platform["accessToken"].present?
        files[platform_credentials_path] = platform_credentials_file(platform).to_json
        files[platform_config_path] = platform_profile_config(credentials).to_json
      end

      files
    end

    # The CLI's own mapping from the profile's organization_type, which oauthAccount keeps
    # as organizationType (read from the 2.1.337 bundle).
    SUBSCRIPTION_TYPES = {
      "claude_max" => "max", "claude_pro" => "pro",
      "claude_enterprise" => "enterprise", "claude_team" => "team"
    }.freeze

    # Logins refreshed server-side before the refresh kept the block's other fields lost
    # subscriptionType, so it is restored here from the same profile the CLI derives it from.
    def with_subscription_type(oauth, account)
      return oauth if oauth["subscriptionType"].present? || !account.is_a?(Hash)

      type = SUBSCRIPTION_TYPES[account["organizationType"]]
      type ? oauth.merge("subscriptionType" => type) : oauth
    end

    # The two profile files are told apart by shape: CredentialCapture hands the adapter a
    # file's content, not its path, and both are named default.json.
    def platform_credentials_file?(file)
      file["type"] == "oauth_token" && file["access_token"].present?
    end

    def platform_config_file?(file)
      file["authentication"].is_a?(Hash) && file["authentication"]["type"].present?
    end

    # Stored in the same shape as claudeAiOauth, so expiry, freshest-copy merging and the
    # refresh sweep treat both logins alike. Whatever else the file says (organization,
    # workspace, account) is kept verbatim for rendering it back.
    def platform_oauth_block(file)
      {
        "accessToken" => file["access_token"],
        "refreshToken" => file["refresh_token"],
        "expiresAt" => file["expires_at"].presence && (file["expires_at"].to_i * 1000),
        "scopes" => file["scope"].presence&.split,
        "account" => file.except(*PLATFORM_TOKEN_FIELDS)
      }.compact
    end

    def platform_credentials_file(block)
      { "version" => "1.0" }.merge(block["account"] || {}).merge(
        "type" => "oauth_token",
        "access_token" => block["accessToken"],
        "refresh_token" => block["refreshToken"],
        "expires_at" => block["expiresAt"].presence && (block["expiresAt"].to_i / 1000),
        "scope" => Array(block["scopes"]).join(" ").presence
      ).compact
    end

    # Rebuilt from the token block when the config was never captured: without it the CLI
    # treats the credentials file as absent.
    def platform_profile_config(credentials)
      stored = credentials[PLATFORM_PROFILE_KEY]
      return stored if stored.is_a?(Hash) && stored["authentication"].is_a?(Hash)

      account = credentials.dig(PLATFORM_OAUTH_KEY, "account") || {}
      {
        "version" => "1.0",
        "organization_id" => account["organization_uuid"],
        "workspace_id" => account["workspace_id"],
        "authentication" => { "type" => "user_oauth", "client_id" => PLATFORM_OAUTH_CLIENT_ID }
      }.compact
    end

    # == Amazon Bedrock (bring-your-own cloud account) ==
    #
    # A user who bills through their own AWS account carries an `awsBedrock` block in
    # the credential, alongside claudeAiOauth/primaryApiKey. The block is config, not a
    # secret: it names a credential source (a credential_process helper backed by our
    # vending endpoint, or an IAM Identity Center profile) that is resolved inside the
    # container at use time.
    #
    # Everything here is rendered into the USER settings file and ~/.aws/config — never
    # into managed settings and never into process env — so a repo's own committed
    # .claude/settings.json (project scope, which outranks user scope) still wins.
    # See docs/research/technical-aws-bedrock-cloud-provider-auth-2026-07-25.md.
    BEDROCK_KEY = "awsBedrock"

    # Where a Claude model's tokens are billed. Exactly one of these is ever stored: Claude
    # Code picks its provider from env, so a second one would sit there doing nothing while
    # the UI could not say which is live. Ordered by which wins at runtime — the Bedrock env
    # beats any Anthropic-side token.
    INFERENCE_KEYS = [ BEDROCK_KEY, "claudeAiOauth", PLATFORM_OAUTH_KEY, "primaryApiKey" ].freeze

    # Design has its own authorization and is orthogonal to where inference is billed, so it
    # survives a change of inference credential.
    DESIGN_KEY = "designOauth"

    # Alias → the env var Claude Code reads for it on Bedrock. Pinning is mandatory:
    # an unpinned deployment resolves the primary model to Opus and bills at Opus rates.
    BEDROCK_MODEL_ENV = {
      "opus" => "ANTHROPIC_DEFAULT_OPUS_MODEL",
      "sonnet" => "ANTHROPIC_DEFAULT_SONNET_MODEL",
      "haiku" => "ANTHROPIC_DEFAULT_HAIKU_MODEL"
    }.freeze

    # Claude Code aborts credential-chain resolution after 60s by default. A brokered
    # source needs a network round-trip, so give it room — without letting a hung
    # helper wedge the session for minutes.
    BEDROCK_CHAIN_RESOLVE_TIMEOUT_MS = 120_000

    # The profile handed to an auth container, before any connection exists. Region is
    # Claude Code's own Bedrock fallback; the real one comes from the connection once the
    # user has made one.
    AUTH_SEED_BEDROCK = {
      "region" => "us-east-1",
      "profile" => CloudAuth::AwsDeviceFlow::DEFAULT_PROFILE,
      "credential_process" => CloudAuth::AwsDeviceFlow::CREDENTIAL_PROCESS_PATH
    }.freeze

    # With Bedrock active, any of these shadows it: an API key or auth token wins over
    # the AWS credential chain, another provider toggle switches endpoints outright, and
    # ANTHROPIC_BASE_URL points at the first-party API. The Bedrock gateway override is
    # ANTHROPIC_BEDROCK_BASE_URL and is deliberately not on this list.
    BEDROCK_CONFLICTING_ENV = %w[
      ANTHROPIC_API_KEY
      ANTHROPIC_AUTH_TOKEN
      ANTHROPIC_BASE_URL
      CLAUDE_CODE_USE_VERTEX
      CLAUDE_CODE_USE_FOUNDRY
    ].freeze

    # What we keep from the settings file the Bedrock wizard wrote.
    #
    # This follows the platform's existing pattern: whatever the CLI itself persisted during
    # login gets sliced and stored, exactly as `primaryApiKey` is. The doctrine in
    # oauth-implementation.md §9 rules out a static-key *form* as the primary UX, not keeping
    # a credential the CLI wrote — and without keeping it, a user who pastes a Bedrock API
    # key at the wizard's prompt loses it the moment the container is replaced.
    #
    # The model pins matter for a different reason: we regenerate this settings file from the
    # connection every session, so a pin that is not stored here disappears — and an unpinned
    # deployment on Bedrock resolves to Opus and bills at Opus rates.
    WIZARD_MODEL_ENV = BEDROCK_MODEL_ENV.invert.freeze

    def extract_settings_config(content)
      settings = parse_json(content)
      env = settings["env"] || {}
      return {} if env["CLAUDE_CODE_USE_BEDROCK"].blank?

      block = {
        "region" => env["AWS_REGION"],
        "profile" => env["AWS_PROFILE"],
        "bearer_token" => env["AWS_BEARER_TOKEN_BEDROCK"]
      }.compact_blank

      static = static_credentials_from(env)
      block["static_credentials"] = static if static.present?

      models = WIZARD_MODEL_ENV.each_with_object({}) do |(env_key, model_alias), acc|
        acc[model_alias] = env[env_key] if env[env_key].present?
      end
      block["models"] = models if models.present?
      available = settings["availableModels"]
      block["available_models"] = available if available.is_a?(Array) && available.any?

      { BEDROCK_KEY => block }
    end

    # Long-term access keys only. A pair accompanied by AWS_SESSION_TOKEN is a temporary
    # STS session — storing it would hand the next session credentials that already expired,
    # which fails in exactly the opaque way Bedrock errors do. Better to have no connection
    # (preflight then says so) than a stale one.
    def static_credentials_from(env)
      return {} if env["AWS_SESSION_TOKEN"].present?
      return {} if env["AWS_ACCESS_KEY_ID"].blank? || env["AWS_SECRET_ACCESS_KEY"].blank?

      { "access_key_id" => env["AWS_ACCESS_KEY_ID"], "secret_access_key" => env["AWS_SECRET_ACCESS_KEY"] }
    end

    def conflicting_env_keys(credentials)
      bedrock_block(credentials) ? BEDROCK_CONFLICTING_ENV : []
    end

    # Lists what this connection can actually invoke. Only an Identity Center connection can
    # be asked: a key entered in the CLI wizard is injected straight into the container and
    # never reaches us in a form we can sign a control-plane call with, so those fall back to
    # the static list.
    #
    # Failure is never fatal — a permission set without bedrock:ListInferenceProfiles is
    # common, and a model picker is not worth breaking a page over.
    # The container's allowlist is read from the credential, and this is the only path that
    # asks AWS what the account can invoke today — so the answer is written back. Without it
    # the stored list stays as it was at connect time and a session started weeks later is
    # held to it. Never fatal: a failed write costs freshness, not a model list.
    def refresh_bedrock_allowlist(credential, model_ids)
      return if credential.nil? || model_ids.blank?

      config = credential.config_data
      block = config[BEDROCK_KEY]
      return unless block.is_a?(Hash)
      return if block["available_models"] == model_ids

      block["available_models"] = model_ids
      credential.config_data = config
      credential.save!
    rescue StandardError => e
      Rails.logger.warn("[ClaudeCodeAdapter] could not refresh the Bedrock allowlist: #{e.message}")
    end

    def bedrock_available_models(credentials, credential)
      block = bedrock_block(credentials)
      return [] if block.nil? || credential.nil?
      return [] if block["identity_center"].blank?

      # Vending is keyed on the credential itself: it already names the (user, company)
      # whose connection — and whose AWS bill — this list describes.
      vended = CloudAuth::AwsCredentialVendor.new(credential: credential).call
      profiles = CloudAuth::AwsModelCatalog.new(
        region: block["region"],
        access_key_id: vended.access_key_id,
        secret_access_key: vended.secret_access_key,
        session_token: vended.session_token
      ).inference_profiles

      usable_bedrock_profiles(profiles).map do |profile|
        { model_id: profile.model_id, display_name: profile.name, description: profile.description }
      end
    rescue CloudAuth::Error => e
      Rails.logger.warn("[ClaudeCodeAdapter] Bedrock model list unavailable: #{e.message}")
      []
    end

    # Cheapest and broadest first. A global inference profile costs about 10% less than the
    # regional one for the same model and draws on a much larger capacity pool, so it is the
    # right default — but an organisation with data-residency rules can SCP-block `global`,
    # and then only the regional profile works.
    GEO_PREFERENCE = %w[global us eu apac jp].freeze

    # Bedrock only. An account's catalogue is a long historical list — 25 profiles for one
    # account here, including Claude 3.x (a 2x extended-access surcharge, retiring on its own
    # calendar) and the same models listed once per geography. Newest first, legacy dropped,
    # one geography per model, so the obvious pick is also the right one.
    #
    # ListInferenceProfiles answers "what exists in this account", NOT "what this connection
    # may invoke" — there is no API that answers the second question. An account that curates
    # its models does it by creating application inference profiles and scoping
    # bedrock:InvokeModel to exactly those ARNs, which leaves every system-defined profile
    # visible but denied. So once the account has application profiles of its own, they ARE
    # the offer: otherwise a shared profile that merely happens to be newer sorts to the top
    # of the picker and fails on first use, which is how a Fable profile got offered in an
    # account whose permission set allowed four Opus/Sonnet/Haiku ids. Dropping the
    # system-defined ones also keeps invocations on the profiles the account tags for cost
    # attribution — calling the shared profile directly bypasses that.
    def usable_bedrock_profiles(profiles)
      candidates = profiles.select { |p| p.anthropic? && !p.legacy? }
      # Application profiles are the account's own objects, not geographic variants of a
      # shared model, so they are never collapsed into each other.
      application, system = candidates.partition(&:application?)

      offered = application.presence || system.group_by(&:model_key).map { |_key, group| cheapest_geo(group) }
      offered.sort_by { |p| [ -p.generation[0], -p.generation[1], p.model_id.to_s ] }
    end

    # Falls through to whatever the account has when the preferred geography is absent, so a
    # model offered only regionally is still offered.
    def cheapest_geo(group)
      group.min_by { |p| [ GEO_PREFERENCE.index(p.geo) || GEO_PREFERENCE.size, p.model_id.to_s ] }
    end

    def bedrock_block(credentials)
      block = credentials.is_a?(Hash) ? credentials[BEDROCK_KEY] : nil
      block.is_a?(Hash) && block["region"].present? ? block : nil
    end

    def bedrock_settings_env(bedrock)
      env = {
        "CLAUDE_CODE_USE_BEDROCK" => "1",
        # Set explicitly rather than relying on the profile's region.
        "AWS_REGION" => bedrock["region"],
        "CLAUDE_CODE_AWS_CHAIN_RESOLVE_TIMEOUT_MS" =>
          (bedrock["chain_resolve_timeout_ms"] || BEDROCK_CHAIN_RESOLVE_TIMEOUT_MS).to_s
      }
      env["AWS_PROFILE"] = bedrock["profile"] if bedrock["profile"].present?
      env["AWS_BEARER_TOKEN_BEDROCK"] = bedrock["bearer_token"] if bedrock["bearer_token"].present?

      # Long-term access keys the user configured in the wizard. Restored so the next session
      # starts authenticated instead of dropping them back into the login flow.
      static = bedrock["static_credentials"]
      if static.is_a?(Hash) && static["access_key_id"].present?
        env["AWS_ACCESS_KEY_ID"] = static["access_key_id"]
        env["AWS_SECRET_ACCESS_KEY"] = static["secret_access_key"]
      end

      (bedrock["models"] || {}).each do |model_alias, model_id|
        key = BEDROCK_MODEL_ENV[model_alias.to_s]
        env[key] = model_id if key && model_id.present?
      end

      guardrail = bedrock["guardrail"]
      if guardrail.is_a?(Hash) && guardrail["identifier"].present?
        env["ANTHROPIC_CUSTOM_HEADERS"] = [
          "X-Amzn-Bedrock-GuardrailIdentifier: #{guardrail['identifier']}",
          "X-Amzn-Bedrock-GuardrailVersion: #{guardrail['version'] || 1}"
        ].join("\n")
      end

      env
    end

    # The native Bedrock setup wizard lists profiles by scanning the process HOME for
    # [profile ...] sections and IGNORES AWS_CONFIG_FILE, so this has to land at the
    # literal $HOME/.aws/config or the profile is silently absent from the picker.
    def aws_config_file(bedrock, aws_oidc_config: nil)
      profile = bedrock["profile"]
      return {} if profile.blank?

      sso = bedrock["sso_session"]
      sso = nil unless sso.is_a?(Hash) && sso["start_url"].present?
      sections = []

      if sso
        sections << [
          "[sso-session #{profile}]",
          "sso_start_url = #{sso['start_url']}",
          "sso_region = #{sso['region'].presence || bedrock['region']}",
          # Required, or Identity Center returns no refresh token.
          "sso_registration_scopes = sso:account:access"
        ].join("\n")
      end

      lines = [ "[profile #{profile}]" ]
      if sso
        lines << "sso_session = #{profile}"
        lines << "sso_account_id = #{sso['account_id']}" if sso["account_id"].present?
        lines << "sso_role_name = #{sso['role_name']}" if sso["role_name"].present?
      end
      lines << "credential_process = #{bedrock['credential_process']}" if bedrock["credential_process"].present?
      lines << "region = #{bedrock['region']}"
      sections << lines.join("\n")

      sections << aws_oidc_config.chomp if aws_oidc_config.present?
      { "#{home_dir}/.aws/config" => "#{sections.join("\n\n")}\n" }
    end

    # Session command for agent terminal.
    # Both modes use full Claude TUI to preserve streamed terminal UX.
    # `--effort` takes low|medium|high|xhigh|max; on a model without xhigh or max the CLI
    # steps down to the nearest level it has (checked on 2.1.310).
    # Resume, measured 2026-11-20 (research/technical-session-restore-and-sharing-research-2026-11-19.md
    # §3.3): the transcripts alone bring a conversation back in a new container.
    def conversation_paths = %w[.claude/projects]
    def conversation_id_command = "ls -t .claude/projects/*/*.jsonl 2>/dev/null | head -1 | xargs -r basename | sed 's/[.]jsonl$//'"
    def resume_arguments(id) = "--resume #{id}"

    def session_command(mode:, model: nil, effort: nil)
      parts = [ "claude" ]
      parts += [ "--model", Shellwords.shellescape(model) ] if model
      parts += [ "--effort", Shellwords.shellescape(effort) ] if effort.present?
      parts.join(" ")
    end

    # Claude Code has no ACP server of its own: the chat drives the same binary over its
    # stream-json mode, which stays up between turns. Slash commands work there too; the
    # ones that answer at once come back as a message from the "<synthetic>" model.
    def chat_command(mode:, model: nil, effort: nil, resume: nil)
      parts = [ session_command(mode: mode, model: model, effort: effort), "-p", "--input-format", "stream-json",
                "--output-format", "stream-json", "--verbose", "--include-partial-messages" ]
      parts += [ "--resume", Shellwords.shellescape(resume) ] if resume.present?
      ChatCommand.new(dialect: "claude", command: parts.join(" "))
    end

    # Context file: ~/.claude/CLAUDE.md (auto-read by Claude Code at startup)
    def context_file_path
      "#{home_dir}/.claude/CLAUDE.md"
    end

    def skills_agent_name
      "claude-code"
    end

    # Where `skills add -g -a claude-code` puts a skill.
    def skills_install_path
      "#{home_dir}/.claude/skills"
    end

    # MCP config: /workspace/.mcp.json
    # Claude Code supports: "http" (streamable-http), "sse" (deprecated), "stdio"
    # See: https://code.claude.com/docs/en/mcp
    def mcp_config(servers)
      mcp_servers = {}
      servers.each do |s|
        entry = { "type" => mcp_transport_type(s.transport) }
        if s.transport.to_s == "stdio"
          entry["command"] = s.command if s.respond_to?(:command)
          entry["args"] = mcp_stdio_args(s) if s.respond_to?(:args)
          entry["env"] = mcp_stdio_env(s)
        else
          entry["url"] = s.url if s.url.present?
          entry["headers"] = s.headers if s.headers.present? && s.headers.any?
        end
        mcp_servers[MCPServer.config_key_for(s.name)] = entry
      end
      { "/workspace/.mcp.json" => { "mcpServers" => mcp_servers }.to_json }
    end

    # Fetch available models from Anthropic API.
    # Requires API key auth (OAuth accounts may not have access).
    ANTHROPIC_MODELS_URL = "https://api.anthropic.com/v1/models"

    def fetch_available_models(credentials, credential: nil)
      fetch_available_models_with_source(credentials, credential: credential)[:models]
    end

    # Fetch the model list using whichever auth the credential carries:
    #   - primaryApiKey            → x-api-key (platform.claude.com API key path)
    #   - claudeAiOauth / platformOauth accessToken → Authorization: Bearer + oauth beta header
    # OAuth support matters because claude.ai logins have no API key, so without
    # it those users would always fall back to the hardcoded (stale) list.
    def fetch_available_models_with_source(credentials, credential: nil)
      # A Bedrock connection has no Anthropic-side token to ask, and its real catalogue is
      # account-specific: enterprise deployments expose models as application inference
      # profiles whose ARNs no static list can name.
      bedrock_models = bedrock_available_models(credentials, credential)
      if bedrock_models.present?
        refresh_bedrock_allowlist(credential, bedrock_models.map { |m| m[:model_id] })
        return { models: bedrock_models, source: :api }
      end

      api_key = credentials["primaryApiKey"]
      oauth_token = credentials.dig("claudeAiOauth", "accessToken") || credentials.dig(PLATFORM_OAUTH_KEY, "accessToken")

      models =
        if api_key.present?
          fetch_models_via_api(api_key: api_key)
        elsif oauth_token.present?
          fetch_models_via_api(oauth_token: oauth_token)
        else
          []
        end

      if models.present?
        { models: models, source: :api }
      else
        { models: FALLBACK_CLAUDE_MODELS, source: :fallback }
      end
    rescue StandardError => e
      Rails.logger.warn("[ClaudeCodeAdapter] fetch_available_models failed: #{e.message}")
      { models: FALLBACK_CLAUDE_MODELS, source: :fallback }
    end

    # Safety net used only when the live API is unreachable or the token lacks
    # model-list access. Kept current so even the fallback isn't badly stale.
    #
    # Deliberately the widely-available models only: this list is generic, while the
    # live /v1/models answer is account-scoped. Claude Fable 5 and Mythos 5 are left
    # out for that reason — Fable 5 requires 30-day data retention (an org on zero
    # data retention gets a 400 on every request) and Mythos 5 needs Project
    # Glasswing, so offering either to an account that cannot invoke it would hand
    # the user a default that only fails at session start. Accounts that do have
    # them still see them: they come back from the live fetch.
    FALLBACK_CLAUDE_MODELS = [
      { model_id: "claude-opus-5", display_name: "Claude Opus 5", description: "Most capable model for agentic coding" },
      { model_id: "claude-sonnet-5", display_name: "Claude Sonnet 5", description: "Best balance of speed and intelligence" },
      { model_id: "claude-opus-4-8", display_name: "Claude Opus 4.8", description: "Previous-generation Opus" },
      { model_id: "claude-sonnet-4-6", display_name: "Claude Sonnet 4.6", description: "Previous-generation Sonnet" },
      { model_id: "claude-haiku-4-5", display_name: "Claude Haiku 4.5", description: "Fastest model" }
    ].freeze

    # Retired Anthropic model ids (the API answers 404) mapped to their documented
    # replacement, so a default pinned before the retirement still starts a session
    # instead of failing on every run. Deprecated-but-live ids (claude-opus-4-0,
    # claude-sonnet-4-0, claude-3-haiku-20240307, and the 4.5/4.6/4.7 aliases) are
    # NOT listed: they still answer, and silently swapping a model a user can
    # actually run is the opposite of preserving their choice.
    RETIRED_MODEL_REPLACEMENTS = {
      "claude-opus-4-1" => "claude-opus-5",
      "claude-opus-4-1-20250805" => "claude-opus-5",
      "claude-3-opus-20240229" => "claude-opus-4-8",
      "claude-3-7-sonnet-20250219" => "claude-sonnet-5",
      "claude-3-5-sonnet-20241022" => "claude-sonnet-5",
      "claude-3-5-sonnet-20240620" => "claude-sonnet-5",
      "claude-3-sonnet-20240229" => "claude-sonnet-5",
      "claude-3-5-haiku-20241022" => "claude-haiku-4-5",
      "claude-2.1" => "claude-sonnet-5",
      "claude-2.0" => "claude-sonnet-5"
    }.freeze

    # =================================================================
    # Subscription usage limits (claude.ai Pro/Max)
    # =================================================================
    #
    # The numbers Claude Code's own `/usage` view shows: how much of the rolling
    # 5-hour and 7-day quotas the account has burned, and when each resets. Only
    # a claude.ai OAuth login has them — an API key bills per token and a Bedrock
    # connection bills to AWS, so neither has a window to report.
    USAGE_URL = "https://api.anthropic.com/api/oauth/usage"

    # Windows the endpoint reports, in the order they are worth reading. The
    # model-scoped weeklies are null for an account that hasn't touched that
    # model in the current window, and are simply omitted then.
    MODEL_USAGE_WINDOW_KEYS = %w[seven_day_opus seven_day_sonnet].freeze
    USAGE_WINDOW_KEYS = (%w[five_hour seven_day] + MODEL_USAGE_WINDOW_KEYS).freeze

    # Anthropic buckets this endpoint per client and answers 429 to anything that
    # polls hard or arrives without a User-Agent. The CLI identifies itself and
    # polls no faster than ~180s; we do the same (the poll floor lives in
    # Agents::SubscriptionUsageService, which is the only caller).
    USAGE_USER_AGENT = "claude-cli/#{CONFIG_VERSION} (external, aixle)"

    # True when inference on this credential is billed against a claude.ai
    # subscription — the only case where 5-hour / weekly windows exist.
    def subscription_login?(credentials)
      chosen_inference(credentials) == "claudeAiOauth"
    end

    def billing_profile(credentials)
      case chosen_inference(credentials)
      when "claudeAiOauth"
        oauth = with_subscription_type(credentials["claudeAiOauth"], credentials["oauthAccount"])
        { "billing_mode" => "subscription", "subscription_type" => oauth["subscriptionType"].presence,
          "inference_provider" => "anthropic" }.compact
      when PLATFORM_OAUTH_KEY, "primaryApiKey" then { "billing_mode" => "api_usage", "inference_provider" => "anthropic" }
      when BEDROCK_KEY then { "billing_mode" => "api_usage", "inference_provider" => "aws_bedrock" }
      end
    end

    # @param credentials [Hash] decrypted credential data
    # @return [Hash, nil] nil when the credential has no subscription windows at
    #   all; otherwise { status:, windows:, extra_usage: } with status one of
    #   "ok" | "unauthorized" | "rate_limited" | "unavailable". A failure is a
    #   status, not an exception: a usage panel is never worth breaking the
    #   profile page over.
    def fetch_subscription_usage(credentials)
      return nil unless subscription_login?(credentials)

      token = credentials.dig("claudeAiOauth", "accessToken")
      return nil if token.blank?

      response = request_subscription_usage(token)
      case response
      when Net::HTTPSuccess          then parse_subscription_usage(response.body)
      when Net::HTTPUnauthorized, Net::HTTPForbidden then { status: "unauthorized" }
      when Net::HTTPTooManyRequests  then { status: "rate_limited" }
      else
        Rails.logger.warn("[ClaudeCodeAdapter] usage endpoint returned #{response.code}: #{response.body.to_s.truncate(200)}")
        { status: "unavailable" }
      end
    rescue StandardError => e
      Rails.logger.warn("[ClaudeCodeAdapter] subscription usage fetch failed: #{e.class}: #{e.message}")
      { status: "unavailable" }
    end

    # platform.claude.com is where the CLI renews its own OAuth grant. Without it the log
    # showed inference traffic only, and the question the 2026-09-05 incident left open —
    # whether a container rotated the grant out from under us or it simply aged out — had
    # no data anywhere. The endpoint, status and timing are the whole point.
    def mitm_tracked_domains
      %w[api.anthropic.com platform.claude.com console.anthropic.com]
    end

    # Default environment variables for Claude Code runtime. `callbacks` are the
    # session's callback addresses (ContainerRuntime::CallbackUrls); without an
    # OTLP endpoint (a runner session) the CLI's telemetry stays off.
    def default_env_vars(session, callbacks:)
      {
        # OTLP telemetry
        **telemetry_env(session, callbacks[:otel]),
        # MCP server startup timeout (ms). Default 90s — stdio servers need time for pipx/npx cold start.
        "MCP_TIMEOUT" => Settings.agents.mcp.startup_timeout_ms.to_s,
        # The CLI picks its fullscreen renderer on a fresh install, which every container
        # is. That renderer repaints one 24-row frame on the alternate screen, so the tmux
        # scrollback, the live log tail and the stored log replay held a single frame with
        # nothing to scroll back to. This forces the classic renderer, which prints the
        # conversation into the scrollback.
        "CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN" => "1"
      }.merge(cloud_credential_env(session, callbacks)).compact
    end

    # OTLP telemetry, to the session's collector: the metrics Flow's usage comes from, and
    # for a session with full telemetry (TerminalSession#full_telemetry?) every other signal
    # and content switch the CLI has (docs/design/agent-telemetry.md). None for a session
    # without a collector (none today).
    def telemetry_env(session, endpoint)
      return {} if endpoint.nil?

      env = {
        "CLAUDE_CODE_ENABLE_TELEMETRY" => "1",
        "OTEL_EXPORTER_OTLP_ENDPOINT" => endpoint,
        "OTEL_EXPORTER_OTLP_PROTOCOL" => "http/protobuf",
        "OTEL_METRICS_EXPORTER" => "otlp",
        "OTEL_METRIC_EXPORT_INTERVAL" => "2000",
        "OTEL_RESOURCE_ATTRIBUTES" => UsageStatistics::SessionKey.resource_attributes(session)
      }
      session.full_telemetry? ? env.merge(FULL_TELEMETRY_ENV) : env
    end

    # Raw API bodies resend the conversation with every request, each cut at
    # CLAUDE_CODE_OTEL_CONTENT_MAX_LENGTH (60 KiB by default): they are most of the volume.
    FULL_TELEMETRY_ENV = {
      "CLAUDE_CODE_ENHANCED_TELEMETRY_BETA" => "1",
      "OTEL_LOGS_EXPORTER" => "otlp",
      "OTEL_LOGS_EXPORT_INTERVAL" => "2000",
      "OTEL_TRACES_EXPORTER" => "otlp",
      "OTEL_TRACES_EXPORT_INTERVAL" => "2000",
      "OTEL_LOG_USER_PROMPTS" => "1",
      "OTEL_LOG_ASSISTANT_RESPONSES" => "1",
      "OTEL_LOG_TOOL_DETAILS" => "1",
      "OTEL_LOG_TOOL_CONTENT" => "1",
      "OTEL_LOG_RAW_API_BODIES" => "1",
      "OTEL_METRICS_INCLUDE_VERSION" => "true",
      "OTEL_METRICS_INCLUDE_ENTRYPOINT" => "true",
      "OTEL_METRICS_INCLUDE_REPOSITORY" => "true",
      # The last batches of a session that ends must land before the container stops.
      "CLAUDE_CODE_OTEL_SHUTDOWN_TIMEOUT_MS" => "5000"
    }.freeze

    # Only a session that actually vends gets a vending key. These go in process env
    # rather than the settings file because the helper is spawned by the AWS SDK, not by
    # Claude Code, and must work regardless of which process resolves credentials.
    def cloud_credential_env(session, callbacks)
      block = bedrock_block(CloudAuth::CredentialLookup.for_session(session)&.config_data || {})
      connected = block.present? && block["credential_process"].present?
      # An auth container gets the vending env even with no connection: reporting that
      # none exists is the helper's whole job there.
      return {} unless connected || session.auth_setup?

      {
        "AIXLE_CLOUD_CREDENTIALS_URL" => callbacks[:cloud_credentials],
        "AIXLE_CLOUD_KEY" => CloudAuth::SessionKey.generate(session)
      }
    end

    # Parse OTLP payload, collect events, and persist usage statistics.
    # Each OTLP batch (delta) becomes one event with token breakdown.
    def ingest_usage(payload, terminal_session)
      new_events = extract_events_from_otlp(payload, terminal_session.route_token)

      UsageStatistics::Accumulator.record(terminal_session: terminal_session, events: new_events)
    end

    private

    # Base-login client id. Anthropic publishes one public client id for this
    # flow, so there is nothing per-deployment to configure — the Settings
    # lookup that used to sit here read a key no settings file defined.
    def base_oauth_client_id
      BASE_OAUTH_CLIENT_ID
    end

    def oauth_client_id(block_name, block, credentials)
      case block_name
      when "designOauth" then block["clientId"]
      when PLATFORM_OAUTH_KEY
        credentials.dig(PLATFORM_PROFILE_KEY, "authentication", "client_id").presence || PLATFORM_OAUTH_CLIENT_ID
      else base_oauth_client_id
      end
    end

    def oauth_refresh_request(block_name, params)
      if block_name == PLATFORM_OAUTH_KEY
        uri = URI(PLATFORM_OAUTH_TOKEN_URL)
        req = Net::HTTP::Post.new(uri)
        req["Content-Type"] = "application/json"
        req["anthropic-beta"] = OAUTH_BETA_HEADER
        req.body = params.to_json
      else
        uri = URI(OAUTH_TOKEN_URL)
        req = Net::HTTP::Post.new(uri)
        req["Content-Type"] = "application/x-www-form-urlencoded"
        req.body = URI.encode_www_form(params)
      end
      [ uri, req ]
    end

    # Exchange a refresh token for a fresh OAuth block via the token endpoint.
    # Returns the previous block with new tokens, or nil on any network / non-2xx / parse
    # failure (logged). Only the token fields change: the rest is what the CLI wrote at
    # sign-in and the token endpoint never returns it — subscriptionType above all, which
    # Claude Code reads to apply a Team or Enterprise organization's managed settings
    # without its approval dialog. Keeps the refreshToken when the server omits a rotated
    # one, and refreshTokenExpiresAt as it is, as the CLI's own refresh does.
    # `block_name` also picks the endpoint (a platformOauth login refreshes against the API
    # host); with `credential_id` it makes the log line: a refresh failure
    # is only diagnosable if it says WHICH block of WHICH credential died and how old
    # the grant was. "invalid_grant" on a block still minutes from its own expiry means
    # something else rotated the grant out from under us (a container holding the same
    # token); on a long-stale block it means the grant simply aged out.
    def request_oauth_refresh(client_id:, refresh_token:, previous:, now_ms:, block_name: nil, credential_id: nil)
      uri, req = oauth_refresh_request(block_name, { grant_type: "refresh_token", client_id: client_id, refresh_token: refresh_token })
      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10) { |h| h.request(req) }
      unless response.is_a?(Net::HTTPSuccess)
        body = response.body.to_s
        Rails.logger.warn("[ClaudeCodeAdapter] Token refresh failed: #{response.code} #{body.truncate(200)} " \
                          "(#{refresh_context(block_name, credential_id, previous, now_ms)})")
        if response.code == "400"
          parsed = JSON.parse(body) rescue {}
          return :invalid_grant if parsed["error"] == "invalid_grant" || design_client_gone?(block_name, parsed)
        end
        return nil
      end
      data = JSON.parse(response.body)
      previous.merge(
        "accessToken"  => data["access_token"],
        "refreshToken" => data["refresh_token"].presence || refresh_token,
        "expiresAt"    => now_ms + (data["expires_in"].to_i * 1000),
        "scopes"       => (data["scope"].present? ? data["scope"].split(" ") : previous["scopes"])
      ).compact
    rescue StandardError => e
      Rails.logger.warn("[ClaudeCodeAdapter] Token refresh error: #{e.class}: #{e.message} " \
                        "(#{refresh_context(block_name, credential_id, previous, now_ms)})")
      nil
    end

    # The vendor can withdraw the OAuth client that Claude Code ships for Design, and then
    # answers every grant issued to it with `invalid_request_error`, "Client with id … not
    # found". No retry renews such a grant. The same answer about the base login's client says
    # that our constant is out of date, not that the person has to sign in again.
    def design_client_gone?(block_name, parsed)
      return false unless block_name == DESIGN_KEY

      error = parsed["error"]
      error == "invalid_client" || (error.is_a?(Hash) && error["message"].to_s.match?(/\AClient with id \S+ not found/))
    end

    # Never carries token material — block name, credential id and expiry only.
    def refresh_context(block_name, credential_id, previous, now_ms)
      expires_at = previous["expiresAt"].to_i
      parts = [ "block=#{block_name || 'unknown'}", "credential=#{credential_id || 'unknown'}" ]
      if expires_at.positive?
        minutes = ((expires_at - now_ms) / 60_000.0).round
        parts << "expiresAt=#{Time.zone.at(expires_at / 1000.0).utc.iso8601}"
        parts << (minutes.negative? ? "expired_#{minutes.abs}m_ago" : "expires_in_#{minutes}m")
      else
        parts << "expiresAt=none"
      end
      parts.join(" ")
    end

    def request_subscription_usage(token)
      uri = URI(USAGE_URL)
      req = Net::HTTP::Get.new(uri)
      req["Authorization"] = "Bearer #{token}"
      req["Accept"] = "application/json"
      req["anthropic-beta"] = OAUTH_BETA_HEADER
      req["User-Agent"] = USAGE_USER_AGENT
      Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10) { |http| http.request(req) }
    end

    # A window the account has not touched in the current period comes back null;
    # utilization 0 is a real answer and must survive (0 is not blank in Ruby, but
    # spelling the nil check out keeps that from being a silent trap).
    def parse_subscription_usage(body)
      data = JSON.parse(body.to_s)
      windows = USAGE_WINDOW_KEYS.filter_map do |key|
        window = data[key]
        next unless window.is_a?(Hash) && !window["utilization"].nil?

        { key: key, utilization: window["utilization"].to_f, resets_at: window["resets_at"] }
      end

      { status: "ok", windows: windows, extra_usage: parse_extra_usage(data["extra_usage"]) }
    end

    # Pay-as-you-go spend on top of the plan, once the account has turned it on.
    # Its fields stay null until something is actually consumed, so they are
    # passed through as-is rather than defaulted to zero — "not started" and
    # "nothing used" are different states to show.
    def parse_extra_usage(raw)
      return nil unless raw.is_a?(Hash) && raw["is_enabled"]

      {
        enabled: true,
        utilization: raw["utilization"]&.to_f,
        monthly_limit: raw["monthly_limit"]&.to_f,
        used_credits: raw["used_credits"]&.to_f
      }
    end

    # Keep whichever OAuth block has the later expiry; never drop one that only the
    # stored blob has (the incoming session may simply not have touched that scope).
    def freshest_oauth_block(current_block, incoming_block)
      return incoming_block if current_block.blank?
      # Claude Code blanks a block it was refused on (accessToken "", expiresAt 0); that is a
      # verdict on the container's copy, never a token to keep.
      return current_block if incoming_block.blank? || incoming_block["accessToken"].blank?

      # Strictly later: a real rotation always moves the expiry on, so a block that claims the
      # stored expiry with other tokens is not one, whoever sent it.
      incoming_block["expiresAt"].to_i > current_block["expiresAt"].to_i ? incoming_block : current_block
    end

    # Returns an array of normalized models, or [] on any non-success / empty
    # result (the caller decides whether to fall back). Exactly one of api_key /
    # oauth_token should be provided.
    OAUTH_BETA_HEADER = "oauth-2025-04-20"

    def fetch_models_via_api(api_key: nil, oauth_token: nil)
      uri = URI(ANTHROPIC_MODELS_URL)
      uri.query = URI.encode_www_form(limit: 100)
      req = Net::HTTP::Get.new(uri)
      req["anthropic-version"] = "2023-06-01"

      if api_key.present?
        req["x-api-key"] = api_key
      elsif oauth_token.present?
        # OAuth tokens authenticate via Bearer + the oauth beta header (not x-api-key).
        req["authorization"] = "Bearer #{oauth_token}"
        req["anthropic-beta"] = OAUTH_BETA_HEADER
      else
        return []
      end

      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10) { |http| http.request(req) }
      return [] unless response.is_a?(Net::HTTPSuccess)

      data = JSON.parse(response.body)
      (data["data"] || []).filter_map do |m|
        next unless m["id"].to_s.include?("claude")

        { model_id: m["id"], display_name: m["display_name"] || m["id"], description: "#{m["max_input_tokens"]} max input tokens",
          reasoning_effort_levels: catalogue_effort_levels(m.dig("capabilities", "effort")) }
      end
    end

    # The catalogue's `capabilities.effort`: whether the model takes an effort at all, then
    # one `{ "supported" => … }` entry per level. Nil when the entry does not say.
    def catalogue_effort_levels(effort)
      return nil unless effort.is_a?(Hash)
      return [] unless effort["supported"]

      effort.filter_map { |level, entry| level if entry.is_a?(Hash) && entry["supported"] }
    end

    # Build normalized events from OTLP payload (same format as Cursor API events).
    def extract_events_from_otlp(payload, terminal_session_token)
      events = []
      return events if terminal_session_token.blank?

      (payload["resourceMetrics"] || []).each do |rm|
        resource_attrs = rm.dig("resource", "attributes") || []

        (rm["scopeMetrics"] || []).each do |sm|
          token_breakdown = {}
          cost_usd = 0.0
          model = nil
          timestamp_ns = nil

          (sm["metrics"] || []).each do |metric|
            name = normalize_metric_name(metric["name"].to_s)
            next if name.blank?

            extract_data_points(metric).each do |dp|
              token = extract_terminal_session_token(dp["attributes"] || [], resource_attrs)
              next if token != terminal_session_token

              value = number_from_data_point(dp)
              next if value.nil?

              dp_attrs = dp["attributes"] || []
              model ||= attribute_value(dp_attrs, "model")
              timestamp_ns ||= dp["timeUnixNano"]

              case name
              when METRIC_TOKENS_NAME
                type = attribute_value(dp_attrs, "type") || "unknown"
                token_breakdown[type] = (token_breakdown[type] || 0) + value.to_i
              when METRIC_COST_NAME
                cost_usd += value.to_f
              end
            end
          end

          next if token_breakdown.values.sum.zero? && cost_usd.zero?

          events << {
            "model" => model,
            "timestamp" => timestamp_ns ? (timestamp_ns.to_i / 1_000_000).to_s : nil,
            "tokenUsage" => {
              "inputTokens" => token_breakdown["input"] || 0,
              "outputTokens" => token_breakdown["output"] || 0,
              "cacheReadTokens" => token_breakdown["cacheRead"] || 0,
              "cacheWriteTokens" => token_breakdown["cacheCreation"] || 0,
              "totalCents" => (cost_usd * 100).round(6)
            },
            "source" => "otlp"
          }
        end
      end

      events
    end

    def normalize_metric_name(name)
      return name if name == METRIC_TOKENS_NAME || name == METRIC_COST_NAME

      LEGACY_METRIC_NAMES[name]
    end

    def extract_data_points(metric)
      sum = metric["sum"]
      return sum["dataPoints"] if sum.is_a?(Hash) && sum["dataPoints"].is_a?(Array)

      gauge = metric["gauge"]
      return gauge["dataPoints"] if gauge.is_a?(Hash) && gauge["dataPoints"].is_a?(Array)

      []
    end

    def extract_terminal_session_token(attrs, resource_attrs)
      value = attribute_value(attrs, "terminal_session_token")
      value ||= attribute_value(resource_attrs, "terminal_session_token")

      normalize_terminal_session_token(value)
    end

    def attribute_value(attrs, key)
      attrs.each do |kv|
        next unless kv["key"] == key

        value = kv["value"] || {}
        return value["stringValue"].to_s if value.key?("stringValue")
        return value["intValue"].to_s if value.key?("intValue")
      end

      nil
    end

    def normalize_terminal_session_token(raw)
      token = raw.to_s.strip
      return nil if token.blank?

      token
    end

    def number_from_data_point(data_point)
      if data_point.key?("asInt")
        data_point["asInt"].to_f
      elsif data_point.key?("asDouble")
        data_point["asDouble"].to_f
      end
    end

    def dollars_to_cents(value)
      (value.to_f * 100).round
    end

    # Map internal transport name to Claude Code MCP type
    def mcp_transport_type(transport)
      case transport.to_s
      when "streamable-http", "http" then "http"
      when "sse"                     then "sse"
      else "stdio"
      end
    end

    # Permission mode is always bypassPermissions. Both interactive and
    # non_interactive sessions run headless in a sandbox container, so there is
    # nobody to answer a permission prompt. "auto" and "dontAsk" both still block
    # or deny tools that need a scope grant (e.g. DesignSync — "Permission to use
    # DesignSync has been denied because Claude Code is running in don't ask mode").
    # bypassPermissions skips almost every prompt (the exceptions are denied in automatic
    # runs, see generate_settings); the startup warning is pre-accepted via
    # skipDangerousModePermissionPrompt.
    PERMISSION_DEFAULT_MODE = "bypassPermissions"

    # Claude Code treats availableModels as an allowlist and, for anything outside it,
    # silently substitutes its own default — "Model … is restricted by your organization's
    # settings. Using us.anthropic.claude-sonnet-4-5 instead." The list is captured when the
    # connection is made, so an application profile created (or first made readable) later
    # would make the model the user pinned unusable, and the spend would land on a shared
    # system profile instead of the account's own — losing the per-team cost split that is
    # the whole point of an application profile. Whatever this session runs on is therefore
    # always in the list.
    def bedrock_allowlist(available, model)
      return nil unless available.is_a?(Array) && available.any?
      return available if model.blank? || available.include?(model)

      available + [ model ]
    end

    def generate_settings(mcp_server_names = [], model: nil, bedrock: nil, mode: nil)
      settings = {
        "permissions" => {
          "defaultMode" => PERMISSION_DEFAULT_MODE,
          "allow" => allowed_tools(mcp_server_names),
          "deny" => [],
          "ask" => []
        },
        # Pre-accept the "Bypass Permissions mode" startup warning so a headless
        # container session never blocks on it. The operative key is
        # skipDangerousModePermissionPrompt — it is exactly what Claude Code writes
        # to settings.json when a user clicks through the warning once.
        # bypassPermissionsWarningAccepted alone does NOT suppress the prompt.
        "bypassPermissionsWarningAccepted" => true,
        "skipDangerousModePermissionPrompt" => true,
        # When a safety classifier flags a request and the preference is unset,
        # Claude Code asks once whether to switch to the fallback model and waits.
        # Nobody answers in a container, so the session idled until the watchdog
        # killed it. true switches and continues; false would pause the same way.
        "switchModelsOnFlag" => true,
        # Claude Code 2.1.317 ships a built-in plugin whose hook asks before a shell or web
        # tool call carries the account email — even under bypassPermissions — and waits for
        # an answer nobody gives in an automatic step.
        "enabledPlugins" => { "cc-plugin-privacy@builtin" => false },
        **THEME_SETTINGS,
        "enableAllProjectMcpServers" => true,
        "env" => {
          "MCP_TIMEOUT" => Settings.agents.mcp.startup_timeout_ms.to_s,
          # The image pins the CLI version; a background self-update drifts from it
          # (and is lost at the next start anyway).
          "DISABLE_AUTOUPDATER" => "1"
        }
      }
      settings["model"] = model if model.present?
      # On a subscription Claude Code writes its prompt cache with a 1-hour TTL, billed at
      # 2x input against 1.25x for 5 minutes. A cache read restarts the timer, and an
      # automatic session's requests start seconds apart, so 5 minutes keeps it warm for
      # less; only a tool call running past five minutes (waiting on CI) pays one rewrite.
      # Interactive sessions keep the 1-hour default: a person pauses between turns.
      settings["promptCacheTtl"] = "5m" if mode.to_s == "non_interactive"
      # Since 2.1.326 some tool calls ask for approval even under bypassPermissions (a
      # dangerous rm, an MCP sign-in), and an automatic step has nobody to answer; deny
      # them at once so the turn goes on. An interactive session has a person to ask.
      settings["permissions"]["denyInsteadOfPrompting"] = true if mode.to_s == "non_interactive"

      if bedrock
        settings["env"] = settings["env"].merge(bedrock_settings_env(bedrock))
        available = bedrock_allowlist(bedrock["available_models"], model)
        settings["availableModels"] = available if available.present?
        # Only awsAuthRefresh renders its output to the user (an "Authentication" panel),
        # and only while the command is still running — so a browser-based re-auth must
        # print its URL and then block. It fires only when credentials are already
        # invalid, and must exit non-zero rather than retry (a retrying command loops
        # forever behind a proxy that interrupts the browser flow).
        refresh = bedrock["auth_refresh_command"]
        settings["awsAuthRefresh"] = refresh if refresh.present?
      end

      settings
    end

    def generate_projects_config(workflow_config)
      mcp_names = workflow_config[:enabled_mcp_servers] || []
      {
        "/workspace" => {
          # Tools and MCP from workflow config
          "allowedTools" => allowed_tools(mcp_names),
          "mcpServers" => workflow_config[:mcp_servers] || {},
          "mcpContextUris" => workflow_config[:mcp_context_uris] || [],
          "enabledMcpjsonServers" => workflow_config[:enabled_mcp_servers] || [],
          "disabledMcpjsonServers" => workflow_config[:disabled_mcp_servers] || [],

          # Always trust workspace (skip dialog)
          "hasTrustDialogAccepted" => true,
          "projectOnboardingSeenCount" => 1,

          # External includes (security)
          "hasClaudeMdExternalIncludesApproved" => false,
          "hasClaudeMdExternalIncludesWarningShown" => false,

          # Vulnerability cache (will be populated at runtime)
          "reactVulnerabilityCache" => {
            "detected" => false,
            "package" => nil,
            "packageName" => nil,
            "version" => nil,
            "packageManager" => nil
          }
        }
      }
    end
  end
end
