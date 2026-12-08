# frozen_string_literal: true

require "net/http"
require "json"

module Agents
  # Cursor CLI adapter for credential handling
  # Config files:
  #   - ~/.config/cursor/auth.json (tokens, Linux XDG path — primary)
  #   - ~/.cursor/auth.json (tokens, alternative path — newer CLI builds)
  #   - ~/.cursor/cli-config.json (settings)
  # Auth: OAuth via Cursor (agent login)
  class CursorCliAdapter < BaseAdapter
    def self.default_config_paths
      [ "~/.cursor/cli-config.json", ".cursorrules" ]
    end

    def config_path
      # Primary auth file (XDG: $XDG_CONFIG_HOME/cursor/auth.json)
      "#{home_dir}/.config/cursor/auth.json"
    end

    # Alternative auth path used by newer Cursor CLI builds
    def config_path_alt
      "#{home_dir}/.cursor/auth.json"
    end

    def home_dir
      "/home/cursor"
    end

    # Comma-separated — watcher checks both paths, accepts whichever has the token
    def auth_watch_path
      "#{config_path},#{config_path_alt}"
    end

    # Both candidate paths for extraction at session cleanup
    def auth_file_paths
      [ config_path, config_path_alt ]
    end

    # Keys that indicate auth is complete
    def auth_required_keys
      %w[accessToken]
    end

    def auth_complete?(config_content)
      config = parse_json(config_content)
      config["accessToken"].present?
    end

    # Cursor's accessToken is a JWT and #refresh! posts to Cursor's token endpoint, so the
    # declaration is :server. That the endpoint has been answering 404 since 2026-09-05 is
    # an open incident, not a different lifecycle — see docs/design/agent-credential-lifecycle.md.
    def credential_lifecycle
      # 60 days, measured: a token issued 2026-09-18 expires 2026-11-16, and a refresh
      # returns another 60. Rotation is :static because the exchange returns no new
      # refresh token — there is no grant family to invalidate, so no holder can be
      # rotated out from under another.
      { expiry: :token, refresh: :server, rotation: :static, nominal_ttl: 60.days }.freeze
    end

    # Cursor's accessToken is a JWT carrying an `exp` claim. Surface its expiry
    # (epoch ms) so AgentCredential#expires_at is populated and the proactive
    # refresh sweep selects the credential before expiry rather than only on 401.
    def token_expires_at(credentials)
      jwt_exp_ms(credentials["accessToken"])
    end

    def rotatable_credential_keys = %w[accessToken refreshToken]

    def credential_identity(credentials)
      jwt_claims(credentials["accessToken"])["sub"].presence
    end

    # Extract only the credentials we need to persist
    def extract_credentials(config_content)
      config = parse_json(config_content)
      config.slice("accessToken", "refreshToken").compact
    end

    # Generate auth.json for a new container
    def generate_config(credentials, _workflow_config = {})
      {
        "accessToken" => credentials["accessToken"],
        "refreshToken" => credentials["refreshToken"]
      }.compact
    end

    # Override to write multiple config files
    def config_files(credentials, workflow_config = {})
      workspace = workflow_config[:workspace] || "/workspace"
      auth_json = generate_config(credentials, workflow_config).to_json
      files = {
        # Auth tokens — write to both paths so any CLI version picks them up
        config_path => auth_json,
        config_path_alt => auth_json,
        # CLI settings with full permissions
        "#{home_dir}/.cursor/cli-config.json" => generate_cli_config(workflow_config).to_json,
        # Workspace trust (skip trust dialog)
        "#{home_dir}/.cursor/projects#{workspace}/.workspace-trusted" => generate_workspace_trust(workspace).to_json
      }
      files["#{home_dir}/.cursor/hooks.json"] = telemetry_hooks.to_json if workflow_config[:full_telemetry]
      files
    end

    # The CLI exports no telemetry; for a session with full telemetry
    # (TerminalSession#full_telemetry?) its hooks report the prompt, every tool call with
    # its input, output and duration, the model's reply and thinking, and the turn's tokens
    # (`stop`, `afterAgentResponse`). An unknown event name makes the CLI drop the whole
    # file. Each hook prints `{}`: for a tool hook, output that is not a JSON object
    # denies the tool. The tool-specific events (shell, MCP, file read and edit) repeat
    # what the generic tool hooks carry, `beforeReadFile` with every file read in full.
    HOOK_EVENTS = %w[sessionStart beforeSubmitPrompt preToolUse postToolUse postToolUseFailure
                     afterAgentThought afterAgentResponse stop subagentStart subagentStop
                     preCompact sessionEnd].freeze

    def telemetry_hooks
      hooks = HOOK_EVENTS.index_with do |event|
        [ { "command" => otlp_hook_command("cursor-agent", event, reply: "{}"), "timeout" => 10 } ]
      end
      { "version" => 1, "hooks" => hooks }
    end

    # Resume, measured 2026-11-20: the chat store is keyed by a hash of /workspace, the
    # same in every container.
    def conversation_paths = %w[.cursor/chats]
    def conversation_id_command = "ls -td .cursor/chats/*/*/ 2>/dev/null | head -1 | xargs -r basename"
    def resume_arguments(id) = "--resume=#{id}"

    # Session command: agent --force (interactive), agent --force -p (non-interactive)
    # --force: auto-approve all tools unless explicitly denied (yolo mode)
    # --disable-auto-update (hidden): every chat otherwise starts a background download of
    # the newest release (~180 MB) two seconds in, replacing the version the image pins.
    # The prompt is appended by AgentSessionStrategy, read from its prompt file.
    #
    # No effort: Cursor takes it as part of the model id (`claude-opus-5-5-high`), which is
    # what the model list offers. A bracket override is accepted only as a model's complete
    # variant string (`claude-opus-5-5[context=300k,effort=low,fast=false]`); a partial one
    # such as `composer-2.5[effort=low]` makes the CLI exit with "Cannot use this model"
    # (task #324, measured on 2026.11.19-f005e9d).
    def session_command(mode:, model: nil, effort: nil)
      command = "agent --force --disable-auto-update"
      model ? "#{command} --model #{Shellwords.shellescape(model)}" : command
    end

    # The interactive CLI connects its MCP servers in the background and fixes a turn's tool
    # set when the turn starts: a prompt given in argv can start before aixle-tools is
    # connected, and every Flow tool call in that turn then fails with "Tool not found"
    # though the tools are listed (2026.12.02-5c6ebdc). No flag or setting makes it wait.
    def prompt_waits_for_tools? = true

    # Context file: /workspace/AGENTS.md (auto-read by Cursor at startup, no git required)
    def context_file_path
      "/workspace/AGENTS.md"
    end

    def skills_agent_name
      "cursor"
    end

    # Where `skills add -g -a cursor` puts a skill: the CLI installs into the
    # agent's own config directory, the same one holding cli-config.json.
    def skills_install_path
      "#{home_dir}/.cursor/skills"
    end

    # MCP config: /workspace/.cursor/mcp.json + pre-approved mcp-approvals.json
    def mcp_config(servers)
      workspace = "/workspace"
      mcp_servers = {}
      approvals = []

      servers.each do |s|
        entry = {}
        if s.transport.to_s == "stdio"
          entry["command"] = s.command if s.respond_to?(:command)
          entry["args"] = mcp_stdio_args(s) if s.respond_to?(:args)
          entry["env"] = mcp_stdio_env(s)
        else
          entry["url"] = s.url if s.url.present?
          entry["headers"] = s.headers if s.headers.present? && s.headers.any?
        end
        key = MCPServer.config_key_for(s.name)
        mcp_servers[key] = entry
        approvals << "#{key}-#{mcp_approval_hash(entry, workspace)}"
      end

      {
        "#{workspace}/.cursor/mcp.json" => { "mcpServers" => mcp_servers }.to_json,
        "#{home_dir}/.cursor/projects#{workspace}/mcp-approvals.json" => approvals.to_json
      }
    end

    # Fetch available models from Cursor API (Connect protocol, JSON format).
    CURSOR_MODELS_URL = "https://api2.cursor.sh/aiserver.v1.AiService/GetUsableModels"
    # Read out of the desktop IDE's own bundle on 2026-09-18 and confirmed against the live
    # endpoint, after our refresh had been answering 404 since 2026-09-05. The IDE's
    # `_performAccessTokenRefresh` posts JSON to `${backendUrl}/oauth/token` with
    # `backendUrl = https://api2.cursor.sh` and the client id below — so of the four things
    # our call specified, only the path was right: the host was wrong
    # (`authenticator.cursor.sh` is a real OAuth server, but a different one, which does not
    # know this client), the body was form-encoded rather than JSON, and the client id was
    # a made-up slug.
    CURSOR_AUTH_URL = "https://api2.cursor.sh/oauth/token"
    CURSOR_CLIENT_ID = "KbZUR41cY7W6zRSdpSUJ7I7mLYBKOCmB"

    def fetch_available_models(credentials, credential: nil)
      access_token = credentials["accessToken"]
      return [] if access_token.blank?

      response = request_models(access_token)

      if response_unauthorized?(response) && credential
        new_token = refresh_for_request!(credential)&.dig("accessToken")
        return [] if new_token.blank?

        response = request_models(new_token)
      end

      return [] unless response.is_a?(Net::HTTPSuccess)

      data = JSON.parse(response.body)
      return [] if data["code"].present?

      parse_models_json(data)
    rescue StandardError => e
      Rails.logger.warn("[CursorCliAdapter] fetch_available_models failed: #{e.message}")
      []
    end

    # Plan-usage windows read from Cursor's dashboard `usage-summary` endpoint —
    # the same source the IDE's own usage view reads. Cursor has no rolling
    # windows like Claude's five-hour bucket: an account carries one allowance per
    # billing period, split across the "Cursor Models" / "Other Models" pools and
    # an optional on-demand pool, so each pool is a window.
    #
    # The stored access token (a JWT) is all the endpoint needs: its `sub` claim
    # is the cookie subject, so nothing extra is configured.
    def fetch_subscription_usage(credentials)
      token = credentials["accessToken"].presence
      return nil if token.blank?

      summary = Cursor::Api.usage_summary(access_token: token)
      { status: "ok", windows: usage_windows(summary), extra_usage: cursor_extra_usage(summary) }
    rescue Cursor::Api::UnauthorizedError
      { status: "unauthorized" }
    rescue Cursor::Api::HTTPError => e
      e.status == 429 ? { status: "rate_limited" } : { status: "unavailable" }
    rescue Cursor::Api::ApiError => e
      Rails.logger.warn("[CursorCliAdapter] subscription usage fetch failed: #{e.class}: #{e.message}")
      { status: "unavailable" }
    end

    # Exchange the stored refresh token for a fresh session token.
    #
    # The response carries `access_token` and `id_token` and NO new refresh token, and
    # `shouldLogout` when the server wants this login ended. The IDE stores the new access
    # token in both slots, and so do we: the refresh token we were given at login carries
    # its own 60-day expiry, so keeping it would let the credential die on schedule however
    # often we refreshed. Writing the new token into both rolls the window forward, which
    # is why a signed-in IDE never has to sign in again.
    #
    # margin_ms is ignored: this agent stores no per-block expiry to compare it against,
    # so a call is already the decision to refresh.
    def perform_refresh!(credential, margin_ms: nil)
      refresh_token = credential.config_data["refreshToken"]
      return { status: :error, detail: "no refresh token stored — sign in again", permanent: true } if refresh_token.blank?

      response = post_token_request(refresh_token)
      unless response.is_a?(Net::HTTPSuccess)
        return { status: :error, detail: "#{response.code}: #{response.body.to_s.truncate(200)}",
                 permanent: response_unauthorized?(response) }
      end

      data = parse_json(response.body)
      # Not an error status: the server answers 200 and asks for the session to end.
      return { status: :error, detail: "cursor session ended — sign in again", permanent: true } if data["shouldLogout"] == true

      new_access = data["access_token"]
      return { status: :error, detail: "token response carried no access_token", permanent: false } if new_access.blank?

      persist_refreshed!(credential, credential.config_data.merge("accessToken" => new_access, "refreshToken" => new_access))
      { status: :refreshed, detail: nil }
    end

    # cursor.com as well as cursor.sh: Cursor has been moving off the .sh domain (the
    # installer already lives on cursor.com), and our own server-side refresh has been
    # answered with a 404 HTML page since 2026-09-05 — which host the CLI actually talks
    # to is exactly what the log has to show. #collect_usage reads only the timing and
    # request ids of AgentService/Run, so no body is kept.
    def mitm_tracked_domains
      %w[cursor.sh cursor.com]
    end

    # CURSOR_CLI_DPOP_LOGIN=0 overrides the server flag (`cli_dpop_login`, 2026.11.22+) that
    # binds a login to a key kept in auth.json and rotates the refresh token on every use:
    # #extract_credentials keeps only the tokens, so the key would not leave the login
    # container and #perform_refresh! could not sign a refresh.
    def default_env_vars(session, callbacks:)
      { "CURSOR_CLI_DPOP_LOGIN" => "0" }.merge(otlp_hook_env(session, callbacks[:otel]))
    end

    # Log files to collect from container after session ends
    def session_log_paths
      super + %w[/var/log/mitm/http.log]
    end


    # Collect and persist usage data at session cleanup.
    #
    # Flow:
    #   1. Parse http2-logger entries from MITM log → RPC windows (request + response timestamps)
    #   2. One API call: [earliest_request, latest_response + 500ms]
    #   3. Match each API event to its RPC window [response_ts, response_ts + 500ms]
    #   4. Persist matched events as UsageStatistic
    def collect_usage(terminal_session, artifacts = {})
      mitm_log = artifacts["logs/http.log"]
      windows = build_rpc_windows(mitm_log)

      if windows.empty?
        Rails.logger.warn("[CursorCliAdapter] No completed AgentService runs in log for session #{terminal_session.id}")
        return
      end

      access_token = resolve_access_token(terminal_session)
      unless access_token
        Rails.logger.warn("[CursorCliAdapter] No access token for session #{terminal_session.id}")
        return
      end

      # Single API call covering all windows.
      api_start = windows.first[:start_ms]
      api_end = windows.last[:response_ms] + RPC_WINDOW_AFTER_RESPONSE_MS
      api_events = fetch_filtered_events(access_token, { start_ms: api_start, end_ms: api_end })

      # Store raw API result in metadata for debugging
      terminal_session.merge_jsonb!(:metadata, "usage_api_result" => {
        "fetched_at" => Time.current.iso8601,
        "time_window" => { "start_ms" => api_start, "end_ms" => api_end },
        "events" => api_events || [],
        "total_fetched" => api_events&.size || 0
      })

      if api_events.blank?
        Rails.logger.warn("[CursorCliAdapter] API returned 0 events for session #{terminal_session.id}")
        return
      end

      correlation = correlate_events(api_events, windows)
      persist_usage_statistic(terminal_session, correlation)
    end

    private

    # The pools in a usage-summary body. `plan` is the account's own allowance; a
    # team-limited account reports the member's included allowance as `overall`,
    # so a disabled `plan` falls back to it. The Cursor Models / Other Models
    # split windows appear only when the vendor reports their percentages — a
    # team-seat `overall` pool has only used/limit, and painting that ratio onto
    # the two split windows would show three identical rows.
    def usage_windows(summary)
      individual = summary["individualUsage"].is_a?(Hash) ? summary["individualUsage"] : {}
      end_ms = cursor_epoch_ms(summary["billingCycleEnd"])
      resets_at = cursor_epoch_ms_to_iso(end_ms)
      duration = cursor_window_minutes(cursor_epoch_ms(summary["billingCycleStart"]), end_ms)

      plan = cursor_prefer_enabled_pool(individual["plan"], individual["overall"])

      [
        cursor_pool_window("cursor_plan", cursor_total_utilization(plan), resets_at, duration),
        cursor_pool_window("cursor_models", cursor_percent(plan, "autoPercentUsed"), resets_at, duration),
        cursor_pool_window("cursor_other_models", cursor_percent(plan, "apiPercentUsed"), resets_at, duration)
      ].compact
    end

    def cursor_pool_window(key, utilization, resets_at, duration)
      return nil if utilization.nil?

      { key: key, utilization: utilization, resets_at: resets_at, window_duration_mins: duration }
    end

    # The plan's overall utilization: its reported percentage, else its raw
    # used/limit ratio (a team-seat account reports only used/limit/remaining).
    def cursor_total_utilization(pool)
      return nil unless pool.is_a?(Hash)

      (cursor_number(pool["totalPercentUsed"]) || cursor_ratio(pool))&.clamp(0.0, 100.0)
    end

    # A pool's own percentage field, with no used/limit fallback: the Cursor
    # Models and Other Models split windows exist only when the vendor reports
    # them.
    def cursor_percent(pool, percent_key)
      return nil unless pool.is_a?(Hash)

      cursor_number(pool[percent_key])&.clamp(0.0, 100.0)
    end

    # On-demand is spend on top of the plan, so it maps to extra_usage (as Codex's
    # spend_control and Claude's extra_usage do), not to a window: a nearly-spent
    # on-demand cap must not read as an exhausted plan to QuotaHold or the picker.
    def cursor_extra_usage(summary)
      individual = summary["individualUsage"].is_a?(Hash) ? summary["individualUsage"] : {}
      on_demand = individual["onDemand"]
      return nil unless on_demand.is_a?(Hash) && on_demand["enabled"] == true

      {
        enabled: true,
        utilization: cursor_on_demand_utilization(on_demand),
        monthly_limit: cursor_number(on_demand["limit"]),
        used_credits: cursor_number(on_demand["used"])
      }
    end

    # On-demand bills against its own cap; its raw allowance avoids the rounding
    # its reported percentage can carry.
    def cursor_on_demand_utilization(on_demand)
      (cursor_ratio(on_demand) || cursor_number(on_demand["totalPercentUsed"]))&.clamp(0.0, 100.0)
    end

    def cursor_ratio(pool)
      used = cursor_number(pool["used"])
      limit = cursor_number(pool["limit"])
      used && limit && limit.positive? ? (used / limit * 100.0) : nil
    end

    def cursor_number(value)
      return nil if value.nil?

      number = Float(value)
      number.finite? ? number : nil
    rescue ArgumentError, TypeError
      nil
    end

    def cursor_prefer_enabled_pool(primary, fallback)
      return fallback if primary.is_a?(Hash) && primary["enabled"] == false && fallback.is_a?(Hash) && fallback["enabled"] == true

      primary.is_a?(Hash) ? primary : fallback
    end

    # Cursor's billing-cycle bounds arrive as ISO 8601 strings from the dashboard
    # (`"2026-11-01T00:00:00.000Z"`); older endpoints reported epoch seconds or
    # milliseconds. Answer epoch milliseconds for either shape.
    def cursor_epoch_ms(value)
      return nil if value.blank?

      if value.is_a?(Numeric)
        value > 1e12 ? value.to_f : value.to_f * 1000
      elsif (text = value.to_s).match?(/\A\d+\z/)
        numeric = text.to_f
        numeric > 1e12 ? numeric : numeric * 1000
      else
        (Time.iso8601(value.to_s).to_f * 1000).round
      end
    rescue ArgumentError, TypeError
      nil
    end

    def cursor_epoch_ms_to_iso(value)
      return nil if value.nil?

      Time.at(value / 1000.0).utc.iso8601
    rescue StandardError
      nil
    end

    def cursor_window_minutes(start_ms, end_ms)
      return nil if start_ms.nil? || end_ms.nil? || end_ms <= start_ms

      ((end_ms - start_ms) / 60_000.0).round
    end

    def request_models(access_token)
      uri = URI(CURSOR_MODELS_URL)
      req = Net::HTTP::Post.new(uri)
      req["Authorization"] = "Bearer #{access_token}"
      req["Content-Type"] = "application/json"
      req["Connect-Protocol-Version"] = "1"
      req.body = "{}"
      Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10) { |http| http.request(req) }
    end

    def response_unauthorized?(response)
      response.code == "401" || response.code == "403"
    end

    # JSON, not form encoding: the endpoint is the IDE's, and the IDE posts JSON.
    def post_token_request(refresh_token)
      uri = URI(CURSOR_AUTH_URL)
      req = Net::HTTP::Post.new(uri)
      req["Content-Type"] = "application/json"
      req.body = {
        grant_type: "refresh_token",
        client_id: CURSOR_CLIENT_ID,
        refresh_token: refresh_token
      }.to_json

      Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10) do |http|
        http.request(req)
      end
    end

    CURSOR_API_BASE = "https://api2.cursor.sh"
    FILTERED_USAGE_ENDPOINT = "/aiserver.v1.DashboardService/GetFilteredUsageEvents"
    API_PAGE_SIZE = 200

    # =========================================================================
    # Cursor Dashboard API
    # =========================================================================

    # The token that paid for this session's usage: the credential of the session's
    # company, never "the user's" — a multi-company user has one per company and the
    # dashboard call must read the account that was actually billed.
    def resolve_access_token(terminal_session)
      credential = SessionCompany.agent_credentials_for(terminal_session)
                                 .find_by(agent_type: "cursor_cli")
      credential&.config_data&.dig("accessToken")
    end

    def fetch_filtered_events(access_token, time_window)
      uri = URI("#{CURSOR_API_BASE}#{FILTERED_USAGE_ENDPOINT}")

      body = {
        startDate: time_window[:start_ms].to_s,
        endDate: time_window[:end_ms].to_s,
        page: 1,
        pageSize: API_PAGE_SIZE
      }

      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = 5
      http.read_timeout = 10

      request = Net::HTTP::Post.new(uri.path)
      request["Authorization"] = "Bearer #{access_token}"
      request["Content-Type"] = "application/json"
      request["Connect-Protocol-Version"] = "1"
      request.body = body.to_json

      response = http.request(request)

      unless response.is_a?(Net::HTTPSuccess)
        Rails.logger.error("[CursorCliAdapter] API returned #{response.code}: #{response.body&.truncate(200)}")
        return nil
      end

      data = JSON.parse(response.body)
      data["usageEventsDisplay"] || []
    rescue StandardError => e
      Rails.logger.error("[CursorCliAdapter] API request error: #{e.class}: #{e.message}")
      nil
    end

    # Billing timestamp ≈ response_headers_ts + 270ms (empirically ±100ms).
    # Use 1s window after response for reliable matching.
    RPC_WINDOW_AFTER_RESPONSE_MS = 1_000

    # =========================================================================
    # Correlation: RPC windows + Dashboard API events
    # =========================================================================

    # Correlate Dashboard API events with RPC time windows.
    # Each window is [response_ts, response_ts + 500ms].
    def correlate_events(api_events, windows)
      matched = match_windows_to_api(api_events, windows)

      windows.each_with_index do |w, i|
        Rails.logger.info(
          "[CursorCliAdapter] Window[#{i}]: resp=#{format_ts(w[:response_ms])} " \
          "rid=#{w[:request_id]}"
        )
      end
      Rails.logger.info(
        "[CursorCliAdapter] Correlation: windows=#{windows.size} " \
        "api=#{api_events.size} → matched=#{matched.size}"
      )

      { matched_events: matched, source: "cursor_api",
        details: { windows_count: windows.size, api_count: api_events.size,
                   matched_count: matched.size } }
    end

    AGENT_SERVICE_RUN_PATH = "/agent.v1.AgentService/Run"
    AGENT_SERVICE_RUN_SSE_PATH = "/agent.v1.AgentService/RunSSE"

    # Build correlation windows from MITM + http2-logger entries.
    #
    # HTTP/2 Run (legacy): http2-logger pairs request/response by x-request-id.
    # HTTP/1 RunSSE (useHttp1ForAgent): mitmproxy logs requests with x-request-id but
    # streaming responses often omit it — pair those by FIFO order per path.
    def build_rpc_windows(log_content)
      requests = {}        # request_id → { start_ms:, request_id:, path: }
      responses = {}       # request_id → response_ms
      pending_by_path = {} # path → [request_id] awaiting a response

      (log_content || "").each_line do |line|
        entry = JSON.parse(line.strip)
        next unless agent_service_run_path?(entry["path"])

        path = entry["path"]
        ts = parse_iso_to_epoch_ms(entry["ts"])
        next unless ts
        source = entry["_source"]
        rid = extract_request_id(entry)

        case entry["direction"]
        when "request"
          next if source == "node-http-logger"
          next if rid.blank?

          requests[rid] = { start_ms: ts, request_id: rid, path: path }
          (pending_by_path[path] ||= []) << rid
        when "response"
          if source == "node-http-logger"
            assign_response_timestamp!(responses, pending_by_path, path, ts)
            next
          end

          if rid.present?
            responses[rid] = ts unless responses.key?(rid)
            pending_by_path[path]&.delete(rid)
          else
            assign_response_timestamp!(responses, pending_by_path, path, ts)
          end
        end
      rescue JSON::ParserError
        next
      end

      requests.values.filter_map do |w|
        response_ms = responses[w[:request_id]]
        next unless response_ms

        w.merge(response_ms: response_ms)
      end.sort_by { |w| w[:start_ms] }
    end

    def assign_response_timestamp!(responses, pending_by_path, path, ts)
      pending_rid = pending_by_path.dig(path)&.first
      return if pending_rid.blank?
      return if responses.key?(pending_rid)

      responses[pending_rid] = ts
      pending_by_path[path].shift
    end

    def agent_service_run_path?(path)
      path == AGENT_SERVICE_RUN_PATH || path == AGENT_SERVICE_RUN_SSE_PATH
    end

    def extract_request_id(entry)
      headers = entry["headers"] || {}
      headers["x-request-id"].presence || headers["X-Request-Id"].presence
    end

    # Match API events to RPC windows: [response_ms, response_ms + 500ms].
    # Billing ≈ response_ts + 270ms (empirically +190–310ms).
    def match_windows_to_api(api_events, windows)
      matched = Set.new

      windows.each do |w|
        lo = w[:response_ms]
        hi = w[:response_ms] + RPC_WINDOW_AFTER_RESPONSE_MS

        api_events.each_with_index do |event, idx|
          next if matched.include?(idx)
          matched.add(idx) if event["timestamp"].to_i.between?(lo, hi)
        end
      end

      matched.map { |idx| api_events[idx] }
    end

    # Parse ISO 8601 timestamp to epoch milliseconds.
    def parse_iso_to_epoch_ms(iso_string)
      return nil if iso_string.blank?

      (Time.parse(iso_string).to_f * 1000).to_i
    rescue ArgumentError
      nil
    end

    # Format epoch_ms as HH:MM:SS.mmm for readable logs.
    def format_ts(epoch_ms)
      Time.at(epoch_ms / 1000.0).utc.strftime("%H:%M:%S.%3N")
    end

    # =========================================================================
    # Usage Persistence (at cleanup)
    # =========================================================================

    def persist_usage_statistic(terminal_session, correlation)
      events = correlation[:matched_events]

      if events.empty?
        Rails.logger.info("[CursorCliAdapter] No usage events for session #{terminal_session.id}")
        return
      end

      totals = aggregate_events(events)
      models = events.map { |e| e["model"] }.compact.uniq

      stat = terminal_session.usage_statistic || terminal_session.build_usage_statistic
      stat.assign_attributes(
        input_tokens: totals[:input_tokens],
        output_tokens: totals[:output_tokens],
        cache_write_tokens: totals[:cache_write_tokens],
        cache_read_tokens: totals[:cache_read_tokens],
        total_cents_precise: totals[:billed_cents],
        cost_cents: totals[:billed_cents].ceil,
        models: models,
        source: correlation[:source],
        events_count: events.size,
        events_data: events
      )
      stat.save!

      details = correlation[:details]
      Rails.logger.info(
        "[CursorCliAdapter] Session #{terminal_session.id} usage: " \
        "#{events.size} events (source=#{correlation[:source]}), " \
        "in=#{totals[:input_tokens]} out=#{totals[:output_tokens]} " \
        "cache_r=#{totals[:cache_read_tokens]} cache_w=#{totals[:cache_write_tokens]} " \
        "billed=$#{'%.2f' % (totals[:billed_cents] / 100.0)}" \
        "#{details[:unmatched_api] ? " unmatched_api=#{details[:unmatched_api]}" : ''}"
      )
    end

    def aggregate_events(events)
      events.each_with_object(
        { input_tokens: 0, output_tokens: 0, cache_write_tokens: 0,
          cache_read_tokens: 0, billed_cents: 0.0 }
      ) do |event, totals|
        usage = event["tokenUsage"] || {}
        totals[:input_tokens] += usage["inputTokens"].to_i
        totals[:output_tokens] += usage["outputTokens"].to_i
        totals[:cache_write_tokens] += usage["cacheWriteTokens"].to_i
        totals[:cache_read_tokens] += usage["cacheReadTokens"].to_i
        totals[:billed_cents] += billed_cents(event, usage)
      end
    end

    # A session costs what Cursor bills, not its tokens' price: `chargedCents` adds Cursor's
    # token rate (`cursorTokenFee`) on Teams plans, and under the pre-Router Auto it was often
    # below `totalCents`. Events older than the field carry only the token price.
    def billed_cents(event, usage)
      (event["chargedCents"] || usage["totalCents"]).to_f
    end

    # =========================================================================
    # OTLP payload helpers
    # =========================================================================

    def generate_cli_config(_workflow_config)
      {
        # Required fields per docs
        "version" => 1,
        "editor" => {
          "vimMode" => false
        },
        "permissions" => {
          # Allow common dev commands
          "allow" => [
            "Shell(ls)", "Shell(cat)", "Shell(head)", "Shell(tail)", "Shell(grep)", "Shell(find)",
            "Shell(git)", "Shell(npm)", "Shell(yarn)", "Shell(pnpm)", "Shell(node)",
            "Shell(python)", "Shell(pip)", "Shell(python3)", "Shell(pip3)",
            "Shell(ruby)", "Shell(bundle)", "Shell(rails)", "Shell(rake)",
            "Shell(make)", "Shell(cargo)", "Shell(go)",
            "Shell(curl)", "Shell(wget)",
            "Shell(mkdir)", "Shell(cp)", "Shell(mv)", "Shell(touch)",
            "Shell(echo)", "Shell(pwd)", "Shell(cd)", "Shell(tree)",
            "Read(**/*)",    # Allow reading all files
            "Write(**/*)",  # Allow writing all files
            "Mcp(*:*)",    # Allow all MCP server tools without confirmation
            "WebFetch(**)"  # Allow fetching any URL (** matches domains and paths)
          ],
          # No Shell(rm): Cursor refuses a whole chained command when one part of it is
          # denied, so `rm -f x && curl …` failed as a refused download. The
          # container is thrown away after the session, and --force runs everything else.
          "deny" => [
            "Shell(sudo)",  # No privilege escalation
            "Read(.env*)",  # Protect env files from reading
            "Write(.env*)"  # Protect env files from writing
          ]
        },
        # Optional fields
        "hasChangedDefaultModel" => false,
        "network" => {
          # HTTP/2 AgentService/Run to api5 bypasses MITM proxy and hangs in interactive mode.
          # HTTP/1 routes through HTTPS_PROXY so mitmproxy + usage logging work.
          "useHttp1ForAgent" => true
        },
        "attribution" => {
          "attributeCommitsToAgent" => true,
          "attributePRsToAgent" => true
        }
      }
    end

    def generate_workspace_trust(workspace)
      {
        "trustedAt" => Time.current.iso8601(3),
        "workspacePath" => workspace
      }
    end

    # Parse models from Connect JSON response.
    # Response structure: { "models": [{ "modelId": "...", "displayName": "...", ... }] }
    # or nested under different keys depending on API version.
    def parse_models_json(data)
      models_raw = data["models"] || data["usableModels"] || []

      models_raw.filter_map do |m|
        model_id = m["modelId"] || m["model_id"] || m["id"]
        next if model_id.blank?

        display_name = m["displayName"] || m["display_name"] || m["name"] || model_id
        description = (m["description"] || "").to_s.truncate(120)

        { model_id: model_id, display_name: display_name, description: description }
      end.uniq { |m| m[:model_id] }
    end

    # Generate MCP approval hash matching Cursor CLI algorithm:
    # sha256(JSON.stringify({path: workspace, server: serverConfig})).substring(0, 16)
    def mcp_approval_hash(server_entry, workspace)
      payload = { "path" => workspace, "server" => server_entry }
      Digest::SHA256.hexdigest(payload.to_json)[0, 16]
    end
  end
end
