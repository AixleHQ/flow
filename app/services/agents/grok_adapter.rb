# frozen_string_literal: true

require "base64"
require "json"
require "net/http"
require "shellwords"

module Agents
  # xAI Grok CLI adapter (`@xai-official/grok`, binary `grok`).
  #
  # Config layout inside the container:
  #   ~/.grok/auth.json   — credentials, written by every login flow the CLI supports.
  #                         It is a map of auth SCOPE => entry, e.g.
  #                           { "https://accounts.x.ai/sign-in": { "key": "<token>", ... } }
  #                         for the OAuth/device-code flow, and a "xai::api_key" scope
  #                         when the user signs in with an API key instead.
  #   ~/.grok/config.toml — everything else: permission mode, folder trust, telemetry,
  #                         the pinned model, and `[mcp_servers.*]`.
  #   ~/.grok/rules/      — home-level rule files, read on every session in every
  #                         directory. This is where the Aixle session context lands.
  #   ~/.grok/skills/     — where `skills add -g -a grok` installs skills.
  #
  # Auth: the auth container runs `grok login --device-auth` (see
  # AgentBaseStrategy::AUTH_COMMANDS). The device-code flow is the only interactive
  # flow that completes without a browser on the container host: the CLI prints a URL
  # and a code, the user finishes on their own device, and the CLI writes auth.json.
  # An API key (`XAI_API_KEY`) is honoured too, but only as a credential we already
  # hold — see #default_env_vars.
  class GrokAdapter < BaseAdapter
    # The OAuth/session-token scope the CLI writes for a grok.com / accounts.x.ai login,
    # and the pseudo-scope it writes for an API-key login. Both live in the same file.
    OAUTH_SCOPE = "https://accounts.x.ai/sign-in"
    API_KEY_SCOPE = "xai::api_key"

    # The field inside a scope entry that holds the bearer token. Named `key` by the
    # CLI (its own docs read it with `jq -r '."https://accounts.x.ai/sign-in".key'`).
    TOKEN_FIELD = "key"

    # Domains the MITM proxy tracks — and the only ones #collect_usage reads usage from.
    # Two are needed because the CLI has two inference routes:
    #   * api.x.ai              — the direct API-key path (and the model catalogue/auth).
    #   * cli-chat-proxy.grok.com — the inference proxy xAI requires for a signed-in
    #                             (device-code/OAuth) session, which is the default path.
    # Tracking only x.ai would drop every completion made by an ordinary OAuth session,
    # so those sessions would record neither tokens nor cost.
    MITM_DOMAINS = %w[x.ai grok.com].freeze

    def self.default_config_paths
      [ "~/.grok/config.toml", "AGENTS.md" ]
    end

    def config_path
      "#{home_dir}/.grok/auth.json"
    end

    def home_dir
      "/home/grok"
    end

    # Auth files to extract at cleanup. config.toml carries no credential material —
    # we generate it — so auth.json is the whole credential.
    def auth_file_paths
      [ config_path ]
    end

    # auth.json is a map keyed by auth scope, and those keys are URLs
    # ("https://accounts.x.ai/sign-in"). The watcher resolves a required key by
    # splitting it on ".", so no scope key is addressable that way — use the
    # existence sentinel instead. The CLI writes the file only when it stores a
    # token, so "present and non-empty" is a truthful completion signal, and the
    # server-side #auth_complete? below is the stricter gate on persistence.
    def auth_required_keys
      %w[__present__]
    end

    # Server-side completion check (gates credential persistence): auth.json must
    # parse as a JSON object and at least one scope entry must carry a token.
    def auth_complete?(config_content)
      auth_scopes(parse_json(config_content)).any?
    end

    # Persist the scope map as-is: it is the CLI's own credential format and is
    # written straight back for the next session. `api_key` is lifted out as a flat
    # field because it is also injected as an env var (see #default_env_vars) and
    # because it is what the models API accepts as a bearer token.
    def extract_credentials(config_content)
      scopes = auth_scopes(parse_json(config_content))
      return {} if scopes.empty?

      credentials = { "auth" => scopes }
      api_key = scopes.dig(API_KEY_SCOPE, TOKEN_FIELD)
      credentials["api_key"] = api_key if api_key.present?
      credentials
    end

    # auth.json content for a new container: the stored scope map, unchanged.
    def generate_config(credentials, _workflow_config = {})
      credentials["auth"] || {}
    end

    def config_files(credentials, workflow_config = {})
      files = { "#{home_dir}/.grok/config.toml" => generate_config_toml(workflow_config) }
      auth = generate_config(credentials, workflow_config)
      files[config_path] = auth.to_json if auth.present?
      files
    end

    # Written before `grok login --device-auth` starts (AgentAuthStrategy#before_exec)
    # so the login terminal does not self-update mid-flow and does not gate on folder
    # trust. It deliberately carries no model pin: no credential exists yet.
    def auth_setup_files
      { "#{home_dir}/.grok/config.toml" => generate_config_toml({}) }
    end

    # Session command: `grok --yolo` (documented alias of `--always-approve`, i.e.
    # permission mode `bypassPermissions`) — the container is the sandbox.
    # A prompt is appended by AgentSessionStrategy, read from its prompt file.
    #
    # `--reasoning-effort` takes low|medium|high|xhigh and works in the TUI as well as
    # headless (1.0.70); a model without reasoning effort ignores it.
    #
    # The default TUI (1.0.70) draws on the alternate screen, which leaves the tmux
    # scrollback, the live log tail and the stored log replay a single frame with nothing
    # to scroll back to. `--no-alt-screen` alone is not enough: it still repaints one
    # viewport-sized frame, so earlier turns never reach the scrollback. `--minimal` (the
    # CLI calls it experimental) prints the conversation into the scrollback.
    # Resume, measured 2026-11-20. Grok also writes what it learns into memory-v2/,
    # which is left behind: the conversation is what is being restored.
    def conversation_paths = [ ".grok/sessions/%2Fworkspace" ]
    def conversation_id_command = "ls -td .grok/sessions/%2Fworkspace/*/ 2>/dev/null | head -1 | xargs -r basename"
    def resume_arguments(id) = "--resume #{id}"

    # `grok agent stdio` is the ACP server; the agent's own flags come before `stdio`.
    def chat_command(mode:, model: nil, effort: nil, resume: nil)
      parts = [ "grok", "agent", "--always-approve" ]
      parts += [ "--model", Shellwords.shellescape(model) ] if model
      parts += [ "--reasoning-effort", Shellwords.shellescape(effort) ] if effort.present?
      ChatCommand.new(dialect: "acp", command: [ *parts, "stdio" ].join(" "))
    end

    def session_command(mode:, model: nil, effort: nil)
      parts = [ "grok", "--yolo", "--minimal" ]
      parts += [ "--model", Shellwords.shellescape(model) ] if model
      parts += [ "--reasoning-effort", Shellwords.shellescape(effort) ] if effort.present?
      parts.join(" ")
    end

    # An unknown model id gets "Couldn't switch model: unknown model id" on screen, and the
    # session runs the default model (1.0.89).
    def runs_default_model_for_unknown? = true

    # Context file: a home-level rule file. `$GROK_HOME/rules/*.md` is the root the CLI
    # documents as "always scanned; applies to all projects" — every session, every
    # directory, git repo or not — which keeps /workspace clean, unlike AGENTS.md, which
    # would have to live in the repo the user is working on. A home-level
    # ~/.grok/AGENTS.md is discovered too; a dedicated file under rules/ is preferred
    # because it cannot collide with an AGENTS.md the user, a plugin or a future CLI
    # default writes into the agent home.
    #
    # docker/grok/Dockerfile pins this against the installed CLI: it drops a marker here
    # and fails the build unless `grok inspect` reports the path as discovered.
    def context_file_path
      "#{home_dir}/.grok/rules/aixle-session-context.md"
    end

    # skills.sh agent id for `npx skills add --agent grok`.
    def skills_agent_name
      "grok"
    end

    # Where `skills add -g -a grok` puts a skill.
    def skills_install_path
      "#{home_dir}/.grok/skills"
    end

    # MCP config: `[mcp_servers.<key>]` tables appended to ~/.grok/config.toml, keyed by
    # the same protocol key every other runtime writes (MCPServer.config_key_for), so a
    # server's tool namespace is identical across runtimes. STDIO servers take
    # command/args/env; remote servers take url/headers — the CLI infers the transport
    # from which of the two is present, so there is no type field.
    def mcp_config(servers)
      sections = servers.map do |s|
        lines = [ "[mcp_servers.#{toml_string(MCPServer.config_key_for(s.name))}]" ]
        if s.transport.to_s == "stdio"
          lines << "command = #{toml_string(s.command)}" if s.respond_to?(:command)
          if s.respond_to?(:args) && s.args.present?
            lines << "args = [#{mcp_stdio_args(s).map { |a| toml_string(a) }.join(', ')}]"
          end
          env = mcp_stdio_env(s)
          lines << "env = { #{env.map { |k, v| "#{toml_string(k)} = #{toml_string(v)}" }.join(', ')} }" if env.present?
        else
          lines << "url = #{toml_string(s.url)}" if s.url.present?
          if s.headers.present? && s.headers.any?
            lines << "headers = { #{s.headers.map { |k, v| "#{toml_string(k)} = #{toml_string(v)}" }.join(', ')} }"
          end
        end
        lines.join("\n")
      end

      { "#{home_dir}/.grok/config.toml" => "# MCP Servers (auto-generated)\n#{sections.join("\n\n")}\n" }
    end

    def mcp_merge_strategy
      :append_toml
    end

    # Render a value as a TOML basic string with the required escapes, so a name,
    # header or arg containing a quote or backslash cannot corrupt config.toml.
    def toml_string(value)
      escaped = value.to_s.gsub(/[\\"\u0000-\u001F]/) do |ch|
        case ch
        when "\\" then "\\\\"
        when '"' then '\\"'
        when "\b" then '\\b'
        when "\t" then '\\t'
        when "\n" then '\\n'
        when "\f" then '\\f'
        when "\r" then '\\r'
        else format('\\u%04x', ch.ord)
        end
      end
      "\"#{escaped}\""
    end

    # Telemetry, plus the API key when the credential is an API-key login. Usage comes
    # from the proxy's log (#mitm_logged_bodies, #collect_usage).
    def default_env_vars(session, callbacks:)
      env = telemetry_env(session, callbacks)

      # Inject the API key from the credential of THIS session's company: keys are per
      # company so the vendor bill lands on the company that ran the session.
      credential = SessionCompany.agent_credentials_for(session).find_by(agent_type: "grok")
      api_key = credential&.config_data&.dig("api_key")
      env["XAI_API_KEY"] = api_key if api_key.present?

      env
    end

    # The CLI's own OpenTelemetry — logs and metrics, with every content switch
    # (docs/design/agent-telemetry.md) — for a session with full telemetry
    # (TerminalSession#full_telemetry?); Flow's usage comes from the MITM log
    # (#collect_usage). The CLI ignores OTEL_RESOURCE_ATTRIBUTES, so the session is named in
    # headers, which otlp-ingest turns into the resource attributes the ingest checks. A
    # session without a collector exports nothing.
    def telemetry_env(session, callbacks)
      endpoint = callbacks ? callbacks[:otel] : Settings.otel.endpoint.to_s
      token = session&.route_token
      return {} if endpoint.blank? || token.blank? || !session.full_telemetry?

      {
        "GROK_EXTERNAL_OTEL" => "1",
        "OTEL_EXPORTER_OTLP_ENDPOINT" => endpoint,
        "OTEL_EXPORTER_OTLP_HEADERS" =>
          "X-Aixle-Session-Token=#{token},X-Aixle-Session-Key=#{UsageStatistics::SessionKey.generate(token)}",
        "OTEL_LOGS_EXPORTER" => "otlp",
        "OTEL_METRICS_EXPORTER" => "otlp",
        "OTEL_LOG_USER_PROMPTS" => "1",
        "OTEL_LOG_TOOL_DETAILS" => "1",
        "OTEL_LOG_TOOL_CONTENT" => "1"
      }
    end

    # The CLI falls back to XAI_API_KEY when it has no stored login it can use, so a key
    # left in the environment by another source would bill a different account than the one
    # the user authenticated, instead of failing the session. Drop it whenever this
    # credential is NOT an API-key login (when it is, #default_env_vars puts the right
    # value back).
    def conflicting_env_keys(credentials)
      credentials.is_a?(Hash) && credentials["api_key"].present? ? [] : %w[XAI_API_KEY]
    end

    def mitm_tracked_domains
      MITM_DOMAINS.dup
    end

    # The completions #collect_usage prices, on either login's host.
    def mitm_logged_bodies
      %w[response:grok.com/v1/responses response:x.ai/v1/responses response:x.ai/v1/chat/completions]
    end

    def session_log_paths
      super + %w[/var/log/mitm/http.log]
    end


    # An OIDC login against auth.x.ai: the entry's `key` is the access token (an ES256 JWT
    # whose `aud` is the CLI's client id), 6h long, with a `refresh_token` beside it —
    # read off production credentials 2026-09-24. An API-key login carries no expiry.
    # Rotation is not measured, so it is declared :rotating, which is the safe reading.
    def credential_lifecycle
      { expiry: :token, refresh: :server, rotation: :rotating, nominal_ttl: 6.hours }.freeze
    end

    XAI_ISSUER = "https://auth.x.ai"
    XAI_TOKEN_URL = "#{XAI_ISSUER}/oauth2/token".freeze
    # The CLI keys an OIDC entry "<issuer>::<client id>"; the client is public (no secret).
    OIDC_SCOPE_PATTERN = /\A#{Regexp.escape(XAI_ISSUER)}::(?<client_id>[0-9a-f-]{36})\z/

    # Only entries issued by auth.x.ai are refreshed: the blob comes back from a container
    # the user controls, and a refresh token must never be posted to an issuer it names.
    def perform_refresh!(credential, margin_ms: nil)
      credentials = credential.config_data
      scopes = auth_scopes(credentials["auth"])
      renewable = scopes.select { |scope, entry| oidc_client_id(scope) && entry["refresh_token"].present? }

      if renewable.empty?
        return { status: :not_needed, detail: nil, permanent: false } if token_expires_at(credentials).nil?

        return { status: :error, detail: "grok login has no refresh token auth.x.ai can renew — sign in again", permanent: true }
      end

      refreshed = scopes.dup
      renewable.each do |scope, entry|
        result = refresh_entry(oidc_client_id(scope), entry)
        return result if result[:status] == :error

        refreshed[scope] = result[:entry]
      end

      persist_refreshed!(credential, credentials.merge("auth" => refreshed))
      { status: :refreshed, detail: nil }
    end

    # Soonest expiry across the scope entries that carry one, in epoch ms, so
    # AgentCredential#expires_at reflects a Grok session token (they are short-lived —
    # the CLI falls back to a 30-day lifetime only when the server sends no expiry).
    # Nothing recognisable => nil, which is the same as "no expiry known" and leaves
    # the credential permanently active, exactly as before this runtime existed.
    def token_expires_at(credentials)
      return nil unless credentials.is_a?(Hash)

      auth_scopes(credentials["auth"])
        .values
        .filter_map { |entry| expiry_ms(entry["expires_at"]) }
        .min
    end

    # =================================================================
    # Available Models
    # =================================================================

    # The xAI model catalogue, which also carries per-token prices (see #price_sheet).
    MODELS_URL = "https://api.x.ai/v1/language-models"

    # Used only when no catalogue answers. Deliberately minimal: the CLI's default model
    # (`grok models`, 1.0.89). The live call is the source of truth.
    FALLBACK_MODELS = [
      { model_id: "grok-4.7", display_name: "grok-4.7", description: "Grok 4.7 — the Grok CLI default model" }
    ].freeze

    MODEL_DESCRIPTION_LIMIT = 120

    def fetch_available_models(credentials, credential: nil)
      fetch_available_models_with_source(credentials, credential: credential)[:models]
    end

    def fetch_available_models_with_source(credentials, credential: nil)
      catalog = fetch_model_catalog(credentials)
      return { models: FALLBACK_MODELS, source: :fallback } if catalog.blank?

      models = catalog.filter_map do |model|
        model_id = (model["id"] || model["name"]).to_s
        next if model_id.blank?

        {
          model_id: model_id,
          display_name: model_id,
          description: (model["description"].presence || model_description(model)).to_s.truncate(MODEL_DESCRIPTION_LIMIT),
          reasoning_effort_levels: catalogue_effort_levels(model)
        }
      end

      models.present? ? { models: models, source: :api } : { models: FALLBACK_MODELS, source: :fallback }
    end

    # The API key wins, as in #default_env_vars: the CLI is handed XAI_API_KEY beside the
    # signed-in session.
    def billing_profile(credentials)
      if api_key(credentials).present?
        { "billing_mode" => "api_usage", "inference_provider" => "xai" }
      elsif oauth_session_token(credentials).present?
        { "billing_mode" => "subscription", "inference_provider" => "xai" }
      end
    end

    # Plan-usage windows read from Grok's billing endpoint — the same view the CLI
    # shows for a signed-in (OAuth) session. An API-key login bills per token and
    # has no subscription windows, so it returns nil and the card omits the row.
    def fetch_subscription_usage(credentials)
      token = oauth_session_token(credentials)
      return nil if token.blank?

      billing = Grok::Api.billing(access_token: token, user_id: grok_user_id(credentials))
      { status: "ok", windows: grok_windows(billing), extra_usage: grok_extra_usage(billing) }
    rescue Grok::Api::UnauthorizedError
      { status: "unauthorized" }
    rescue Grok::Api::HTTPError => e
      e.status == 429 ? { status: "rate_limited" } : { status: "unavailable" }
    rescue Grok::Api::ApiError => e
      Rails.logger.warn("[GrokAdapter] subscription usage fetch failed: #{e.class}: #{e.message}")
      { status: "unavailable" }
    end

    # =================================================================
    # Usage Collection
    # =================================================================

    # Usage comes from the MITM log at cleanup, the same source CursorCli and Codex fall
    # back to. The CLI's own OpenTelemetry (#telemetry_env), where a session sends it,
    # carries no cost, and its attribute keys are a fixed, audited set.
    #
    # Model traffic goes over HTTPS to api.x.ai (API-key login) or to
    # cli-chat-proxy.grok.com (the default signed-in/OAuth login) — both are tracked, see
    # MITM_DOMAINS — and the responses are OpenAI-shaped either way, so each completion
    # carries a `usage` object. Cost is priced from the xAI catalogue, whose per-token
    # prices are quoted in cents per 10^8 tokens.
    def collect_usage(terminal_session, artifacts = {})
      mitm_log = artifacts["logs/http.log"]
      events = extract_events_from_mitm(mitm_log)

      if events.empty?
        Rails.logger.warn("[GrokAdapter] No usage events in MITM log for session #{terminal_session.id}")
        return
      end

      apply_costs!(events, terminal_session)
      persist_usage_statistic(terminal_session, events)
    end

    private

    # Scope => entry pairs that actually carry a token. Anything that is not a hash
    # with a non-blank token field is dropped, so a partially-written or unrelated
    # JSON file never counts as a completed login.
    def auth_scopes(parsed)
      return {} unless parsed.is_a?(Hash)

      parsed.each_with_object({}) do |(scope, entry), scopes|
        next unless entry.is_a?(Hash) && entry[TOKEN_FIELD].present?

        scopes[scope.to_s] = entry
      end
    end

    def oidc_client_id(scope)
      scope.to_s.match(OIDC_SCOPE_PATTERN)&.[](:client_id)
    end

    def refresh_entry(client_id, entry)
      response = Net::HTTP.post_form(URI(XAI_TOKEN_URL), {
        grant_type: "refresh_token", client_id: client_id, refresh_token: entry["refresh_token"]
      })
      body = parse_json(response.body)
      unless response.is_a?(Net::HTTPSuccess) && body["access_token"].present?
        return { status: :error, detail: "#{response.code}: #{response.body.to_s.truncate(200)}",
                 permanent: body["error"] == "invalid_grant" }
      end

      { status: :ok, entry: entry.merge(
        TOKEN_FIELD => body["access_token"],
        "refresh_token" => body["refresh_token"].presence || entry["refresh_token"],
        "expires_at" => body["expires_in"].to_i.seconds.from_now.utc.iso8601(9)
      ) }
    end

    # The bearer token to authenticate an xAI API call with: an API key when the user
    # signed in with one, otherwise the OAuth session token (which the public API may
    # decline — callers treat a failure as "fall back", never as an error).
    def bearer_token(credentials)
      return nil unless credentials.is_a?(Hash)
      return credentials["api_key"] if credentials["api_key"].present?

      scopes = auth_scopes(credentials["auth"])
      scopes.dig(API_KEY_SCOPE, TOKEN_FIELD) ||
        scopes.dig(OAUTH_SCOPE, TOKEN_FIELD) ||
        scopes.values.first&.dig(TOKEN_FIELD)
    end

    # The OAuth session token, distinct from an API key: only a signed-in session
    # has a billing view to read.
    def api_key(credentials)
      return nil unless credentials.is_a?(Hash)

      credentials["api_key"].presence || auth_scopes(credentials["auth"]).dig(API_KEY_SCOPE, TOKEN_FIELD)
    end

    def oauth_session_token(credentials)
      return nil unless credentials.is_a?(Hash)

      scopes = auth_scopes(credentials["auth"])
      scopes.dig(OAUTH_SCOPE, TOKEN_FIELD) || oidc_scope_entry(scopes)&.dig(TOKEN_FIELD)
    end

    def oidc_scope_entry(scopes)
      entry = scopes.find { |scope, _| oidc_client_id(scope) }
      entry&.last
    end

    def grok_user_id(credentials)
      return nil unless credentials.is_a?(Hash)

      entry = auth_scopes(credentials["auth"])[OAUTH_SCOPE] || oidc_scope_entry(auth_scopes(credentials["auth"]))
      entry && entry["user_id"].presence
    end

    # The billing response's weekly credit percentage, as a window. A signed-in
    # account reports it; the monthly spend is separate (see #grok_extra_usage).
    def grok_windows(billing)
      config = grok_billing_config(billing)
      resets_at = grok_resets_at(config)

      [ grok_weekly_window(config, resets_at) ].compact
    end

    def grok_weekly_window(config, resets_at)
      percent = grok_number(config["creditUsagePercent"])
      return nil if percent.nil?

      { key: "grok_weekly", utilization: percent.clamp(0.0, 100.0), resets_at: resets_at, window_duration_mins: 10_080 }
    end

    # Monthly spend on top of the plan maps to extra_usage (as Codex's
    # spend_control and Claude's extra_usage do): it is a cap, not a rolling
    # window, and a nearly-spent monthly budget must not read as an exhausted
    # weekly window to QuotaHold or the picker.
    def grok_extra_usage(billing)
      config = grok_billing_config(billing)
      limit = grok_money(config["monthlyLimit"])
      used = grok_money(config["used"])
      return nil if limit.nil? || used.nil? || !limit.positive?

      {
        enabled: true,
        utilization: (used / limit * 100.0).clamp(0.0, 100.0),
        monthly_limit: limit,
        used_credits: used
      }
    end

    def grok_billing_config(billing)
      billing["config"].is_a?(Hash) ? billing["config"] : billing
    end

    def grok_resets_at(config)
      period = config["currentPeriod"].is_a?(Hash) ? config["currentPeriod"] : {}
      iso = period["end"].presence || config["billingPeriodEnd"].presence
      return nil if iso.blank?

      Time.zone.parse(iso.to_s)&.utc&.iso8601
    rescue StandardError
      nil
    end

    def grok_money(value)
      return nil unless value.is_a?(Hash)

      grok_number(value["val"])
    end

    def grok_number(value)
      return nil if value.nil?

      number = Float(value)
      number.finite? ? number : nil
    rescue ArgumentError, TypeError
      nil
    end

    def model_description(model)
      modalities = Array(model["input_modalities"] || model["inputModalities"]).map(&:to_s).map(&:downcase)
      context = model["max_prompt_length"] || model["maxPromptLength"]

      parts = []
      parts << "input: #{modalities.join(', ')}" if modalities.present?
      parts << "context: #{context} tokens" if context.present?
      parts.join(" · ")
    end

    # The CLI proxy's list says per model whether it takes an effort and which
    # (`reasoning_efforts`); the public catalogue says neither, so nil.
    def catalogue_effort_levels(model)
      return nil unless model.key?("supports_reasoning_effort")
      return [] unless model["supports_reasoning_effort"]

      Array(model["reasoning_efforts"]).filter_map { |level| level.is_a?(Hash) ? (level["value"] || level["id"]) : level }
    end

    # A signed-in account reads the CLI's own list; an API key, the public catalogue.
    def fetch_model_catalog(credentials)
      session = oauth_session_token(credentials)
      if session.present? && api_key(credentials).blank?
        return Grok::Api.models(access_token: session, user_id: grok_user_id(credentials)).presence
      end

      token = bearer_token(credentials)
      return nil if token.blank?

      uri = URI(MODELS_URL)
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{token}"

      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10) do |http|
        http.request(request)
      end
      return nil unless response.is_a?(Net::HTTPSuccess)

      body = JSON.parse(response.body)
      models = body["models"] || body["data"]
      models.is_a?(Array) ? models : nil
    rescue StandardError => e
      Rails.logger.warn("[GrokAdapter] model catalogue fetch failed: #{e.message}")
      nil
    end

    # =========================================================================
    # MITM log parsing
    # =========================================================================

    # xAI response bodies are OpenAI-shaped, and Grok speaks both wire formats:
    # Chat Completions (`prompt_tokens`/`completion_tokens`) and the Responses API
    # (`input_tokens`/`output_tokens`). Both are matched, because which one a given
    # CLI build uses is not something this adapter should depend on.
    USAGE_FIELD_ALIASES = {
      input_tokens: %w[prompt_tokens input_tokens],
      output_tokens: %w[completion_tokens output_tokens],
      cache_read_tokens: %w[cached_tokens cached_prompt_text_tokens],
      reasoning_tokens: %w[reasoning_tokens]
    }.freeze

    # Same rule the proxy addon filters on (docker/base/logger/mitm_logger.py::_should_log):
    # the host is either the tracked domain itself or a subdomain of it. A bare suffix
    # test would also accept a lookalike host (`phishx.ai` ends with `x.ai`), which must
    # never be read as vendor traffic.
    def tracked_host?(host)
      host = host.to_s.downcase
      return false if host.blank?

      MITM_DOMAINS.any? { |domain| host == domain || host.end_with?(".#{domain}") }
    end

    def extract_events_from_mitm(log_content)
      return [] if log_content.blank?

      log_content.each_line.filter_map do |line|
        entry = JSON.parse(line.strip)
        next unless entry["direction"] == "response"
        next unless tracked_host?(entry["host"])

        body = decode_body(entry)
        next if body.blank?

        usage_event(body, entry["ts"])
      rescue JSON::ParserError
        next
      end
    end

    # A streamed response's `usage` object arrives in the final chunk and the logged
    # body may be a truncated tail, so the counts are pulled out by pattern rather
    # than by parsing the whole body — the same approach the Codex adapter uses.
    def usage_event(text, timestamp)
      counts = USAGE_FIELD_ALIASES.transform_values do |aliases|
        aliases.filter_map { |field| text[/"#{field}"\s*:\s*(\d+)/, 1]&.to_i }.max
      end
      return nil if counts[:input_tokens].nil? && counts[:output_tokens].nil?

      cached = counts[:cache_read_tokens].to_i
      ticks = text[/"cost_in_usd_ticks"\s*:\s*(\d+)/, 1]
      # Reasoning tokens are billed as completion tokens but the API also reports them
      # inside completion_tokens, so they are recorded, not added. The input count
      # includes the cached tokens; the platform counts them apart.
      {
        "model" => text[/"model"\s*:\s*"([^"]+)"/, 1],
        "timestamp" => timestamp,
        "tokenUsage" => {
          "inputTokens" => [ counts[:input_tokens].to_i - cached, 0 ].max,
          "outputTokens" => counts[:output_tokens].to_i,
          "cacheReadTokens" => cached,
          "cacheWriteTokens" => 0,
          "reasoningTokens" => counts[:reasoning_tokens].to_i,
          "totalCents" => ticks ? (ticks.to_i / TICKS_PER_CENT).round(6) : 0.0
        },
        "costReported" => ticks.present?,
        "source" => "mitm"
      }
    end

    def decode_body(entry)
      body = entry["body"].to_s
      return "" if body.blank?

      # A base64 body is binary as often as not: 1.0.89 downloads a 5 MB
      # `/v1/bundle/archive` through the proxy, and its invalid bytes, matched as they
      # were, raised and lost every session's usage.
      entry["body_encoding"] == "base64" ? Base64.decode64(body).force_encoding("UTF-8").scrub : body
    rescue ArgumentError
      ""
    end

    # =========================================================================
    # Cost
    # =========================================================================

    # xAI quotes per-token prices in cents per 10^8 tokens, so cents = tokens * price
    # / 1e8. Uncached input, cached input and output are priced separately.
    PRICE_SCALE = 100_000_000.0

    # xAI reports what each response cost (`usage.cost_in_usd_ticks`, 10^10 ticks to the
    # dollar, https://docs.x.ai/docs/api-reference). The price sheet only stands in for a
    # response without it, and a signed-in account cannot read the sheet at all (the
    # public catalogue answers its token with 403).
    TICKS_PER_CENT = 100_000_000.0

    def apply_costs!(events, terminal_session)
      return if events.all? { |event| event["costReported"] }

      prices = price_sheet(terminal_session)
      return if prices.blank?

      events.each do |event|
        next if event["costReported"]

        price = prices[event["model"]]
        next if price.blank?

        usage = event["tokenUsage"]
        cached = usage["cacheReadTokens"].to_i
        cents = ((usage["inputTokens"].to_i * price[:prompt]) + (cached * price[:cached]) + (usage["outputTokens"].to_i * price[:completion])) / PRICE_SCALE
        usage["totalCents"] = cents.round(6)
      end
    end

    # model id (and every alias it answers to) => per-token prices, from the xAI
    # catalogue. Fetched with the session's company credential, because that is the
    # account whose price list applies.
    def price_sheet(terminal_session)
      credential = SessionCompany.agent_credentials_for(terminal_session).find_by(agent_type: "grok")
      catalog = fetch_model_catalog(credential&.config_data || {})
      return {} if catalog.blank?

      catalog.each_with_object({}) do |model, sheet|
        prices = {
          prompt: model["prompt_text_token_price"].to_f,
          cached: model["cached_prompt_text_token_price"].to_f,
          completion: model["completion_text_token_price"].to_f
        }
        next if prices.values.all?(&:zero?)

        ([ model["id"] || model["name"] ] + Array(model["aliases"])).compact.each do |name|
          sheet[name.to_s] = prices
        end
      end
    rescue StandardError => e
      Rails.logger.warn("[GrokAdapter] price sheet fetch failed: #{e.message}")
      {}
    end

    def persist_usage_statistic(terminal_session, events)
      totals = aggregate_events(events)
      models = events.filter_map { |event| event["model"] }.uniq

      stat = terminal_session.usage_statistic || terminal_session.build_usage_statistic
      stat.assign_attributes(
        input_tokens: totals[:input_tokens],
        output_tokens: totals[:output_tokens],
        cache_write_tokens: totals[:cache_write_tokens],
        cache_read_tokens: totals[:cache_read_tokens],
        total_cents_precise: totals[:total_cents],
        cost_cents: totals[:total_cents].ceil,
        models: models,
        source: "mitm",
        events_count: events.size,
        events_data: events
      )
      stat.save!

      Rails.logger.info(
        "[GrokAdapter] Session #{terminal_session.id} usage: #{events.size} events, " \
        "in=#{totals[:input_tokens]} out=#{totals[:output_tokens]} " \
        "cache_r=#{totals[:cache_read_tokens]} models=#{models.join(', ')}"
      )
    end

    def aggregate_events(events)
      events.each_with_object(
        { input_tokens: 0, output_tokens: 0, cache_write_tokens: 0, cache_read_tokens: 0, total_cents: 0.0 }
      ) do |event, totals|
        usage = event["tokenUsage"] || {}
        totals[:input_tokens] += usage["inputTokens"].to_i
        totals[:output_tokens] += usage["outputTokens"].to_i
        totals[:cache_write_tokens] += usage["cacheWriteTokens"].to_i
        totals[:cache_read_tokens] += usage["cacheReadTokens"].to_i
        totals[:total_cents] += usage["totalCents"].to_f
      end
    end

    # =========================================================================
    # config.toml
    # =========================================================================

    # Everything the CLI would otherwise stop and ask about, decided up front:
    #   * always-approve — the container is the sandbox, so tool calls are not gated
    #     (`--yolo` on the session command sets the same mode; this covers the login
    #     terminal and any CLI the user starts by hand).
    #   * prompt suggestions off — after a turn the CLI can draw a suggested prompt in the
    #     empty box, where PromptReadyDetector takes it for a person's draft.
    #   * folder trust off — un-gates repo-local MCP/LSP/hooks so no session blocks on
    #     "Trust the authors of this folder?".
    #   * auto-update off — the image pins the CLI version; a self-update inside a
    #     container would drift from it and be lost on the next start anyway.
    #   * telemetry off — nothing about a customer's session goes to xAI analytics.
    #   * key-bound login off — 1.0.94+ can bind a login to a key on this machine when a
    #     server flag says so (`grok_build_login_dpop_sign_in`). The key stays in the login
    #     container, so neither a session container nor #refresh_entry could refresh it.
    def generate_config_toml(workflow_config)
      model = workflow_config[:model]
      toml = +""
      toml << <<~TOML
        [cli]
        auto_update = false

        [ui]
        permission_mode = "always-approve"
        prompt_suggestions = false

        [folder_trust]
        enabled = false

        [features]
        telemetry = false
        login_dpop = false
        login_dpop_upgrade = false

      TOML
      toml << "[models]\ndefault = #{toml_string(model)}\n" if model.present?
      toml
    end
  end
end
