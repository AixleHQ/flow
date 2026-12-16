# frozen_string_literal: true

require "json"
require "net/http"
require "shellwords"

module Agents
  # OpenCode V2 adapter (github.com/anomalyco/opencode, binary `opencode`). One coding agent
  # in front of many model providers: the person signs in to one of them in OpenCode's own
  # login, and the sessions run on it. Design: docs/design/opencode-runtime/design.md.
  #
  # Container layout (image docker/opencode):
  #   ~/.config/opencode/opencode.json — config: permissions, MCP servers, instructions
  #   ~/.config/opencode/aixle-session-context.md — the session context, named in `instructions`
  #   ~/.config/opencode/skills/ — skills
  #   ~/.local/share/opencode/opencode.db — OpenCode's SQLite store: credentials and sessions
  #   ~/.aixle/opencode-auth.json — the login's `opencode auth export` (/opt/aixle/opencode-login)
  #   ~/.aixle/opencode-import.json — the credential handed to a session, imported then deleted
  #   ~/.aixle/opencode-credential.json, opencode-usage.json — what /opt/aixle/opencode-sync
  #     copies out of the database for the write-back and for usage
  #   ~/.aixle/opencode-conversation/<id>.json — a suspended conversation's export, which
  #     /opt/aixle/opencode-conversation saves and loads
  #   ~/.aixle/opencode-usage-baseline.json — the totals a loaded conversation came with
  #
  # The stored credential is one entry of `opencode auth export`:
  #   { "id", "integrationID", "label", "active", "value" }
  # where `value` is { "type" => "key", "key", "metadata"? } or
  # { "type" => "oauth", "methodID", "access", "refresh", "expires", "metadata"? }.
  class OpencodeAdapter < BaseAdapter
    HOME = "/home/opencode"
    WORKSPACE = "/workspace"
    CONFIG_DIR = "#{HOME}/.config/opencode".freeze
    AIXLE_DIR = "#{HOME}/.aixle".freeze
    LOGIN_EXPORT_PATH = "#{AIXLE_DIR}/opencode-auth.json".freeze
    IMPORT_PATH = "#{AIXLE_DIR}/opencode-import.json".freeze
    WRITEBACK_PATH = "#{AIXLE_DIR}/opencode-credential.json".freeze
    USAGE_PATH = "#{AIXLE_DIR}/opencode-usage.json".freeze
    # Only a restored session has a baseline. Declared as a glob, because a glob that matches
    # nothing is not reported as a missing log (Sessions::LogCollector#report_unmatched).
    BASELINE_PATH = "#{AIXLE_DIR}/opencode-usage-baseline*.json".freeze
    CONVERSATION_COMMAND = "/opt/aixle/opencode-conversation"
    LOGIN_COMMAND = "/opt/aixle/opencode-login"
    SESSION_LAUNCHER = "/opt/aixle/opencode-session"
    # Commands exec'd into the container run as the pane does: root, with HOME=/home/opencode.
    # OpenCode's database and log are root's once the login or the session has started, so a
    # command run through `su opencode` fails on them.
    IMPORT_COMMAND = "/opt/aixle/opencode-import"

    # Present in the export once OpenCode has stored a credential.
    AUTH_MARKER = '"integrationID"'

    # `external` credentials (an AWS profile, Google ADC, `az`) need the cloud's own login in
    # the session container; DigitalOcean's sign-in cannot finish in a container at all.
    SUPPORTED_TYPES = %w[key oauth].freeze
    UNSUPPORTED_INTEGRATIONS = %w[digitalocean].freeze
    # LiteLLM's SSO sign-in renews its token inside the container, which nothing here has
    # checked; its API key, which carries the proxy address in `metadata.baseURL`, does not renew.
    KEY_ONLY_INTEGRATIONS = %w[litellm].freeze

    # OpenCode answers every permission by this rule: `opencode mini` has no `--auto`, and a
    # project's own opencode.json cannot ask a question that nobody in an automatic session
    # would answer.
    PERMISSIONS = [ { "action" => "*", "resource" => "*", "effect" => "allow" } ].freeze

    # The providers sessions most often run on, for the proxy log. Any other provider works
    # the same; its traffic is only not logged.
    MITM_DOMAINS = %w[openai.com chatgpt.com anthropic.com x.ai opencode.ai gitlab.com snowflakecomputing.com
                      githubcopilot.com openrouter.ai].freeze

    MODELS_METADATA_KEY = "opencode_models"
    INTEGRATION_METADATA_KEY = "opencode_integration"
    USAGE_SOURCE = "opencode_sqlite"
    OTEL_SOURCE = "otlp_opencode"
    # The span OpenCode closes after each model call, with the call's tokens and cost.
    STEP_SPAN = "SessionStep.attempt"
    RECONCILED_KEY = "opencode_usage_reconciled_at"
    USAGE_FIELDS = %w[inputTokens outputTokens cacheReadTokens cacheWriteTokens totalCents].freeze

    # Token endpoints OpenCode renews against, by integration (read from OpenCode's provider
    # plugins at 2.5.1, docs/design/opencode-runtime/design.md §4.4). Renewal goes through the
    # refresh broker, so Flow is the one place a refresh token is spent.
    OPENAI_ISSUER = "https://auth.openai.com"
    OPENAI_CODEX_TOKEN_URL = "#{OPENAI_ISSUER}/oauth/token".freeze
    OPENAI_CODEX_CLIENT_ID = "app_EMoamEEZ73f0CkXaXp7hrann"
    OPENAI_CODEX_METHODS = %w[chatgpt-browser chatgpt-headless].freeze
    OPENAI_SHARING_TOKEN_URL = "#{OPENAI_ISSUER}/api/accounts/oauth/token".freeze
    OPENAI_SHARING_RESOURCE = "https://api.openai.com/v1"
    OPENAI_SHARING_METHOD = "chatgpt-token-sharing"
    XAI_TOKEN_URL = "https://auth.x.ai/oauth2/token"
    XAI_CLIENT_ID = "b1a00492-073a-47ea-816f-4c329264a828"
    GITLAB_DEFAULT_INSTANCE = "https://gitlab.com"
    GITLAB_REDIRECT_URI = "http://127.0.0.1:8080/callback"
    # Credentials without a recorded client were issued by the opencode-gitlab-auth plugin.
    GITLAB_LEGACY_CLIENT_ID = "1d89f9fdb23ee96d4e603201f6861dab6e143c5c3c00469a018a2d94bdc03d4e"
    OPENCODE_CONSOLE = "https://opencode.ai/console"
    OPENCODE_CONSOLE_CLIENT_ID = "opencode-cli"
    SNOWFLAKE_CLIENT_ID = "LOCAL_APPLICATION"
    SNOWFLAKE_ACCOUNT = /\A[A-Za-z0-9](?:[A-Za-z0-9_.-]*[A-Za-z0-9])?\z/

    # The integrations whose refresh replaces the grant it renewed (auth-variants O1–O3, O6–O8,
    # O10 with single-use tokens). A key, a Copilot token and a Poe key do not renew at all.
    ROTATING_INTEGRATIONS = %w[openai xai gitlab opencode snowflake-cortex].freeze

    # The metadata a container may never change: it names the account, the client and the
    # host a refresh token is sent to.
    IDENTITY_METADATA_KEYS = %w[accountID account clientID instanceUrl server email baseURL].freeze

    def self.default_config_paths
      [ "~/.config/opencode/opencode.json" ]
    end

    def home_dir = HOME
    def config_path = "#{CONFIG_DIR}/opencode.json"

    # =================================================================
    # Sign-in
    # =================================================================

    # The login's export, and in a session the sidecar's copy of the stored row (cleanup reads
    # both lists; each container has only one of the two files).
    def auth_file_paths
      [ LOGIN_EXPORT_PATH, WRITEBACK_PATH ]
    end

    def auth_watch_path
      LOGIN_EXPORT_PATH
    end

    def auth_required_keys
      [ "__contains__:#{AUTH_MARKER}" ]
    end

    def auth_complete?(config_content)
      credential_entry(config_content).present?
    end

    def extract_credentials(config_content)
      credential_entry(config_content) || {}
    end

    def credential_identity(credentials)
      entry = normalized(credentials)
      return nil if entry.nil?

      metadata = entry.dig("value", "metadata").is_a?(Hash) ? entry.dig("value", "metadata") : {}
      [ entry["integrationID"], entry.dig("value", "methodID"), metadata.slice(*IDENTITY_METADATA_KEYS).sort ].to_json
    end

    # =================================================================
    # Files and launch
    # =================================================================

    def generate_config(_credentials, workflow_config = {})
      {
        "permissions" => PERMISSIONS,
        "update" => "disable",
        "share" => "disabled",
        "snapshots" => false,
        "instructions" => [ context_file_path ],
        "enabled_providers" => workflow_config[:providers].presence
      }.compact
    end

    # The providers of the models the picker offers (#provider_models). Left to itself,
    # OpenCode counts OpenCode Zen among the providers of any sign-in and may pick its
    # default model there, which an OpenCode Go subscription is refused: "billed from your
    # balance, not your Go subscription".
    def session_settings_from(credential)
      providers = Array(credential&.metadata&.dig(MODELS_METADATA_KEY)).grep(String).map { |id| id.split("/").first }.uniq
      providers.any? ? { providers: providers } : {}
    end

    def config_files(credentials, workflow_config = {})
      { config_path => generate_config(credentials, workflow_config).to_json }.merge(credential_files(credentials))
    end

    # The credential as a one-entry export, which /opt/aixle/opencode-session imports and
    # deletes before OpenCode starts.
    def credential_files(credentials)
      entry = normalized(credentials)
      entry ? { IMPORT_PATH => [ entry ].to_json } : {}
    end

    def private_file_paths
      [ IMPORT_PATH ]
    end

    # A running OpenCode reads its credential from its database on every model request, so
    # a renewed token is imported there rather than left in a file nothing reads. The import
    # goes through the session's proxy (docker/opencode/aixle-opencode-import.sh).
    def deliver_credential(runtime, container_id, credentials)
      return false unless super

      stdout, stderr, status = runtime.exec(container_id, [ IMPORT_COMMAND ], stdout: true, stderr: true)
      return true if status.to_i.zero?

      Rails.logger.warn("[OpencodeAdapter] import into the running session failed (#{status}): " \
                        "#{Array(stderr).join.strip.presence || Array(stdout).join.strip}")
      false
    end

    # `opencode mini` in both modes, so the live terminal shows the agent working. The full
    # TUI draws on the alternate screen, which leaves the stored session log a shell prompt
    # once it exits; mini prints the conversation into the terminal and leaves it there.
    # The model goes in through OPENCODE_CONFIG_CONTENT, a config layer over opencode.json,
    # as `provider/model`.
    # OpenCode's reasoning effort is a per-model variant, which the registry does not offer
    # yet (its `reasoning_effort` note), so the model runs at its default one.
    def session_command(mode:, model: nil, effort: nil)
      parts = []
      parts << "OPENCODE_CONFIG_CONTENT=#{Shellwords.shellescape({ 'model' => model }.to_json)}" if model.present?
      parts += [ SESSION_LAUNCHER, "mini", "--standalone" ]
      parts.join(" ")
    end

    def prompt_argument(prompt) = "--prompt #{prompt}"

    # The same launcher as the TUI's, which imports the credential and starts the sync
    # sidecar the usage comes from, with `acp` in place of `mini`.
    def chat_command(mode:, model: nil, effort: nil, resume: nil)
      env = "OPENCODE_CONFIG_CONTENT=#{Shellwords.shellescape({ 'model' => model }.to_json)}" if model.present?
      ChatCommand.new(dialect: "acp", command: "#{SESSION_LAUNCHER} acp", env: env)
    end

    def context_file_path
      "#{CONFIG_DIR}/aixle-session-context.md"
    end

    def skills_agent_name
      "opencode"
    end

    # OpenCode reads skills from its global config directory (measured on 2.4.6).
    def skills_install_path
      "#{CONFIG_DIR}/skills"
    end

    # `codemode` off keeps each MCP tool in the model's own tool list instead of behind
    # OpenCode's code-execution tool, where an agent may never find finish_session.
    # `oauth` off stops OpenCode from starting an OAuth sign-in for a server that already
    # authenticates by header.
    def mcp_config(servers)
      entries = servers.to_h do |s|
        entry = if s.transport.to_s == "stdio"
          { "type" => "local", "command" => [ s.command, *mcp_stdio_args(s) ], "environment" => mcp_stdio_env(s) }
        else
          { "type" => "remote", "url" => s.url, "headers" => (s.headers.presence || {}).to_h, "oauth" => false }
        end
        [ MCPServer.config_key_for(s.name), entry.merge("codemode" => false) ]
      end
      { config_path => { "mcp" => { "servers" => entries } }.to_json }
    end

    def mcp_merge_strategy
      :merge_json
    end

    # The database holds the credentials next to the conversations, so a suspend saves the
    # conversation's `opencode session export`, written by the command that prints its id.
    def conversation_paths = [ ".aixle/opencode-conversation" ]
    def conversation_id_command = "#{CONVERSATION_COMMAND} save"
    def resume_arguments(id) = "--session #{id}"

    # A credential's provider decides which environment variables OpenCode reads; a stored
    # credential outranks them all (measured on 2.4.6), so none is cleared here.
    #
    # OpenCode exports its traces and logs to the session's collector, every 5 seconds and
    # on exit, and names the session from OTEL_RESOURCE_ATTRIBUTES (both measured on 2.4.6).
    # It has no switch for its logs or for message content: its logs are its own diagnostics,
    # and no signal carries prompts, replies or tool output. `callbacks` are a runner
    # session's callback addresses; without them the session is hosted.
    def default_env_vars(session = nil, callbacks: nil)
      otel = callbacks ? callbacks[:otel].to_s : Settings.otel.endpoint.to_s
      attributes = UsageStatistics::SessionKey.resource_attributes(session) if otel.present?
      {
        "OPENCODE_DISABLE_FREE_MODELS" => "1",
        "OPENCODE_DISABLE_AUTOUPDATE" => "1",
        "OPENCODE_FLAGS" => "litellm",
        "OTEL_EXPORTER_OTLP_ENDPOINT" => (otel if attributes),
        "OTEL_RESOURCE_ATTRIBUTES" => attributes
      }.compact_blank
    end

    # =================================================================
    # Models
    # =================================================================

    # Read from `opencode models` in the login container (#collect_credential_metadata): the
    # catalogue OpenCode offers for the signed-in provider. Until then the picker offers the
    # default, which OpenCode picks for the provider.
    def fetch_available_models(credentials, credential: nil)
      fetch_available_models_with_source(credentials, credential: credential)[:models]
    end

    def fetch_available_models_with_source(_credentials, credential: nil)
      models = Array(credential&.metadata&.dig(MODELS_METADATA_KEY)).grep(String).uniq.map do |id|
        { model_id: id, display_name: id, description: nil }
      end
      { models: models, source: models.any? ? :api : :fallback }
    end

    # Only where the credential was just made. OpenCode renews every due credential when it
    # starts, and a command exec'd into a session container has none of the proxy variables
    # the entrypoint exports, so there a renewal would bypass the broker and spend a refresh
    # token the stored credential still holds.
    def collect_credential_metadata(runtime, container, credential, phase)
      entry = normalized(credential&.config_data)
      return {} if entry.nil? || phase != :auth

      stdout, _stderr, status = runtime.exec(
        container, [ "sh", "-c", "cd #{WORKSPACE} && opencode models --standalone </dev/null 2>/dev/null" ],
        stdout: true, stderr: true
      )
      return { INTEGRATION_METADATA_KEY => entry["integrationID"] } unless status.to_i.zero?

      models = provider_models(Array(stdout).join.split, entry["integrationID"])
      { INTEGRATION_METADATA_KEY => entry["integrationID"], MODELS_METADATA_KEY => models.presence }.compact
    rescue StandardError => e
      Rails.logger.warn("[OpencodeAdapter] could not read the model list: #{e.class}: #{e.message}")
      {}
    end

    # =================================================================
    # Credential lifecycle
    # =================================================================

    # An OAuth credential carries its expiry and Flow renews it (#perform_refresh!); a key,
    # a GitHub Copilot token and a Poe key carry none, so the sweep never selects them.
    def credential_lifecycle
      { expiry: :token, refresh: :server, rotation: :rotating, nominal_ttl: nil }.freeze
    end

    def rotation_for(config = nil)
      entry = normalized(config)
      return :rotating if entry.nil?

      ROTATING_INTEGRATIONS.include?(entry["integrationID"]) && oauth?(entry) ? :rotating : :static
    end

    def token_expires_at(credentials)
      entry = normalized(credentials)
      return nil unless entry && oauth?(entry)

      expires = entry.dig("value", "expires").to_i
      expires.positive? ? expires : nil
    end

    # The container may replace the tokens of the stored OAuth credential and nothing else:
    # not the provider, the method, the account, the client or the host a refresh is sent to.
    def merge_container_credentials(current, incoming, credential_id:)
      held = normalized(current)
      taken = normalized(incoming)
      return refuse_merge(:no_rotatable_keys, credential_id, current) unless held && taken && oauth?(held) && oauth?(taken)
      return refuse_merge(:identity_changed, credential_id, current) unless credential_identity(held) == credential_identity(taken)

      rotated = held.deep_dup
      rotated["value"] = held["value"].merge(taken["value"].slice("access", "refresh", "expires"))
      return refuse_merge(:not_fresher, credential_id, current) if rotated == held
      return refuse_merge(:not_fresher, credential_id, current) unless token_expires_at(rotated).to_i > token_expires_at(held).to_i
      return refuse_merge(:implausible_expiry, credential_id, current) unless plausible_expiry?(rotated)

      rotated
    end

    def writeback_file_paths
      [ WRITEBACK_PATH ]
    end

    def refresh_broker_endpoints
      [ OPENAI_CODEX_TOKEN_URL, OPENAI_SHARING_TOKEN_URL, XAI_TOKEN_URL, "#{GITLAB_DEFAULT_INSTANCE}/oauth/token",
        "#{OPENCODE_CONSOLE}/auth/device/token" ].map { |url| broker_endpoint(url) }
    end

    # Only the endpoint this credential renews against: a GitLab instance and a Snowflake
    # account have their own hosts, and nothing else the session sends is the broker's.
    def refresh_broker_endpoints_for(credentials)
      entry = normalized(credentials)
      request = entry && oauth?(entry) ? refresh_request(entry) : nil
      request && request[:url] ? [ broker_endpoint(request[:url]) ] : []
    end

    def refresh_tokens(credentials)
      entry = normalized(credentials)
      token = entry && oauth?(entry) ? entry.dig("value", "refresh") : nil
      token.present? ? { "value" => token } : {}
    end

    # The broker's block is `value`, whose expiry OpenCode keeps as `expires`.
    def refresh_block_expires_at(block)
      block.is_a?(Hash) ? block["expires"].to_i : 0
    end

    # Every vendor here answers a refresh in the OAuth shape OpenCode parses: access token,
    # refresh token, lifetime in seconds. OpenCode reads a ChatGPT login's account from the
    # answer's `id_token` and throws without one (2.4.6); the stored credential keeps no ID
    # token, and the access token carries the same account claim, which OpenCode falls back to.
    def token_response(block)
      return nil unless block.is_a?(Hash) && block["access"].present? && block["refresh"].present?

      expires_in = ((block["expires"].to_i - (Time.current.to_f * 1000)) / 1000).floor
      response = { "token_type" => "Bearer", "access_token" => block["access"], "refresh_token" => block["refresh"],
                   "expires_in" => expires_in }
      OPENAI_CODEX_METHODS.include?(block["methodID"]) ? response.merge("id_token" => block["access"]) : response
    end

    def perform_refresh!(credential, margin_ms: nil, blocks: nil)
      entry = normalized(credential.config_data)
      return NOT_REFRESHABLE unless entry && oauth?(entry) && entry.dig("value", "refresh").present?

      request = refresh_request(entry)
      return NOT_REFRESHABLE if request.nil?
      return { status: :error, detail: request[:error], permanent: true } if request[:error]

      tokens = post_token_request(request)
      return tokens if tokens[:status] == :error

      persist_refreshed!(credential, renewed_entry(entry, tokens[:body], default_ttl: request.fetch(:ttl, 3600)))
      { status: :refreshed, detail: nil, persisted: true }
    rescue SafeHttp::UnsafeUrl => e
      { status: :error, detail: "#{request[:url]} #{e.message}", permanent: e.message != "does not resolve" }
    rescue StandardError => e
      { status: :error, detail: "#{e.class}: #{e.message}", permanent: false }
    end

    # =================================================================
    # Logs and usage
    # =================================================================

    def mitm_tracked_domains
      MITM_DOMAINS.dup
    end

    # Stopped before the logs are read. OpenCode (mini and the server it starts) exports
    # its last spans on SIGTERM and exits within a second; the sidecar copies the usage
    # totals once more. Anchored at the start of the command line, so neither tmux, whose
    # command line holds the launch command, nor the shell running `pkill -f` matches.
    def telemetry_flush_process = "^((/usr/local/bin/)?opencode|python3 /opt/aixle/opencode-sync)( |$)"

    def session_log_paths
      super + [ USAGE_PATH, BASELINE_PATH ]
    end

    # One event per model call, streamed: each `SessionStep.attempt` span carries the call's
    # tokens and OpenCode's cost for it.
    def ingest_usage(payload, terminal_session)
      return :accepted if terminal_session.metadata.to_h[RECONCILED_KEY].present?

      events = step_events(payload, terminal_session)
      return :accepted if events.empty?

      UsageStatistics::Accumulator.record(terminal_session: terminal_session, events: events, source: OTEL_SOURCE)
    end

    # OpenCode's own totals per session (`session_v2`), which the sidecar copies out of its
    # database, subagents' sessions included. They also hold what no step span reports (the
    # title OpenCode generates) and the calls whose spans never left the container, so
    # cleanup records, per OpenCode session, what the totals hold beyond the streamed
    # events. The session is marked first, so a span that arrives from then on is dropped
    # instead of counted twice. A restored session's conversation came with the totals of the
    # sessions before it, which they recorded; those are not counted again.
    def collect_usage(terminal_session, artifacts = {})
      return if terminal_session.metadata.to_h[RECONCILED_KEY].present?

      totals = usage_totals(artifacts, USAGE_PATH)
      return if totals.empty?

      terminal_session.merge_jsonb!(:metadata, RECONCILED_KEY => Time.current.utc.iso8601)
      streamed = streamed_usage(terminal_session.reload)
      baseline = usage_totals(artifacts, BASELINE_PATH).group_by { |total| total["conversationId"] }
      events = totals.filter_map do |total|
        id = total["conversationId"]
        unstreamed_usage(total, recorded_usage([ streamed[id], *Array(baseline[id]).map { |row| row["tokenUsage"] } ]))
      end
      return if events.empty?

      UsageStatistics::Accumulator.record(terminal_session: terminal_session, events: events, source: USAGE_SOURCE)
    end

    private

    def credential_entry(content)
      entries = parse_json_array(content)
      return nil unless entries.is_a?(Array) && entries.size == 1

      entry = normalized(entries.first)
      return nil if entry.nil? || UNSUPPORTED_INTEGRATIONS.include?(entry["integrationID"])
      return nil if KEY_ONLY_INTEGRATIONS.include?(entry["integrationID"]) && oauth?(entry)

      entry
    end

    # The stored entry, or nil when the hash is not one OpenCode credential Flow can run on.
    def normalized(credentials)
      return nil unless credentials.is_a?(Hash)

      entry = credentials.deep_stringify_keys
      value = entry["value"]
      return nil unless entry["integrationID"].is_a?(String) && entry["integrationID"].present?
      return nil unless value.is_a?(Hash) && SUPPORTED_TYPES.include?(value["type"])
      return nil if value["type"] == "key" && value["key"].blank?
      return nil if value["type"] == "oauth" && value["access"].blank?

      entry.slice("id", "integrationID", "label", "active", "value")
    end

    def oauth?(entry) = entry.dig("value", "type") == "oauth"

    def parse_json_array(content)
      return nil if content.blank?

      JSON.parse(content)
    rescue JSON::ParserError
      nil
    end

    def provider_models(lines, integration)
      ids = lines.select { |line| line.include?("/") }
      own = ids.select { |id| id.start_with?("#{integration}/") }
      (own.presence || ids.reject { |id| id.start_with?("opencode/") }).uniq
    end

    # The renewal request OpenCode itself would send for this credential, or nil for one that
    # does not renew.
    def refresh_request(entry)
      value = entry["value"]
      metadata = value["metadata"].is_a?(Hash) ? value["metadata"] : {}
      refresh = value["refresh"]

      case entry["integrationID"]
      when "openai"
        if value["methodID"] == OPENAI_SHARING_METHOD
          return { error: "this ChatGPT sign-in has no registered client — sign in again" } if metadata["clientID"].blank?

          form(OPENAI_SHARING_TOKEN_URL, grant_type: "refresh_token", client_id: metadata["clientID"],
                                         refresh_token: refresh, resource: OPENAI_SHARING_RESOURCE)
        else
          form(OPENAI_CODEX_TOKEN_URL, grant_type: "refresh_token", refresh_token: refresh, client_id: OPENAI_CODEX_CLIENT_ID)
        end
      when "xai"
        form(XAI_TOKEN_URL, grant_type: "refresh_token", refresh_token: refresh, client_id: XAI_CLIENT_ID)
      when "gitlab"
        instance = (metadata["instanceUrl"].presence || GITLAB_DEFAULT_INSTANCE).to_s.chomp("/")
        return { error: "the GitLab instance #{instance} is not an https address — sign in again" } unless https?(instance)

        form("#{instance}/oauth/token", grant_type: "refresh_token", refresh_token: refresh,
                                        redirect_uri: GITLAB_REDIRECT_URI,
                                        client_id: metadata["clientID"].presence || GITLAB_LEGACY_CLIENT_ID)
          .merge(ttl: 7200)
      when "opencode"
        server = (metadata["server"].presence || OPENCODE_CONSOLE).to_s.sub(%r{\Ahttps://console\.opencode\.ai(?=/|\z)}, OPENCODE_CONSOLE)
        return { error: "the OpenCode Console at #{server} is not one Flow renews against — sign in again" } unless server == OPENCODE_CONSOLE

        { url: "#{server}/auth/device/token", json: { grant_type: "refresh_token", refresh_token: refresh,
                                                      client_id: OPENCODE_CONSOLE_CLIENT_ID } }
      when "snowflake-cortex"
        account = metadata["account"].to_s.strip.downcase.sub(%r{\Ahttps?://}, "").sub(%r{/+\z}, "").sub(/\.snowflakecomputing\.com\z/, "")
        return { error: "the Snowflake account is missing — sign in again" } unless account.match?(SNOWFLAKE_ACCOUNT)

        form("https://#{account}.snowflakecomputing.com/oauth/token-request", grant_type: "refresh_token",
             refresh_token: refresh, client_id: SNOWFLAKE_CLIENT_ID)
          .merge(basic: [ SNOWFLAKE_CLIENT_ID, SNOWFLAKE_CLIENT_ID ], ttl: 600)
      end
    end

    def form(url, **params) = { url: url, form: params }

    def broker_endpoint(url) = URI(url).then { |uri| "#{uri.host}#{uri.path}".downcase }

    def https?(url)
      uri = URI.parse(url)
      uri.scheme == "https" && uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil?
    rescue URI::InvalidURIError
      false
    end

    def post_token_request(request)
      uri = URI(request[:url])
      http_request = Net::HTTP::Post.new(uri)
      http_request["Accept"] = "application/json"
      if request[:json]
        http_request["Content-Type"] = "application/json"
        http_request.body = request[:json].to_json
      else
        http_request.set_form_data(request[:form])
      end
      http_request.basic_auth(*request[:basic]) if request[:basic]

      # A GitLab instance comes from the credential, and the refresh token is posted to it
      # from Flow's own network.
      response = SafeHttp.http_for(uri, open_timeout: 10, read_timeout: 30).start { |http| http.request(http_request) }
      body = parse_json(response.body)
      return { status: :ok, body: body } if response.is_a?(Net::HTTPSuccess) && body["access_token"].present?

      { status: :error, detail: "#{uri.host} #{response.code}: #{response.body.to_s.truncate(200)}",
        permanent: rejected_grant?(response, body) }
    end

    # The vendor refused the grant itself, so no retry can help: the person signs in again.
    def rejected_grant?(response, body)
      return true if %w[invalid_grant invalid_client].include?(body["error"].to_s)

      response.code.to_i == 401
    end

    # A lifetime the vendor leaves out is the one OpenCode assumes for it.
    def renewed_entry(entry, body, default_ttl:)
      value = entry["value"].merge(
        "access" => body["access_token"],
        "refresh" => body["refresh_token"].presence || entry.dig("value", "refresh"),
        "expires" => ((Time.current.to_f + (body["expires_in"] || default_ttl).to_i) * 1000).to_i
      )
      entry.merge("value" => value)
    end

    def step_events(payload, terminal_session)
      token = terminal_session.route_token
      return [] if token.blank?

      Array(payload["resourceSpans"]).flat_map do |resource_span|
        next [] unless otlp_value(resource_span.dig("resource", "attributes"), "terminal_session_token") == token

        Array(resource_span["scopeSpans"]).flat_map do |scope_span|
          Array(scope_span["spans"]).filter_map { |span| step_event(span) }
        end
      end
    end

    # The span's input count includes the cached tokens, which the platform counts apart;
    # its output count includes the reasoning tokens, which the platform counts as output.
    def step_event(span)
      return nil unless span.is_a?(Hash) && span["name"] == STEP_SPAN

      attrs = span["attributes"]
      input = otlp_value(attrs, "gen_ai.usage.input_tokens")
      output = otlp_value(attrs, "gen_ai.usage.output_tokens")
      return nil if input.nil? && output.nil?

      cache_read = otlp_value(attrs, "gen_ai.usage.cache_read.input_tokens").to_i
      cache_write = otlp_value(attrs, "gen_ai.usage.cache_creation.input_tokens").to_i
      model = [ otlp_value(attrs, "gen_ai.provider.name"), otlp_value(attrs, "gen_ai.request.model") ].compact.join("/")
      {
        "model" => model.presence || "unknown",
        "timestamp" => Time.zone.at(span["endTimeUnixNano"].to_i / 1_000_000_000.0).utc.iso8601,
        "tokenUsage" => {
          "inputTokens" => [ input.to_i - cache_read - cache_write, 0 ].max,
          "outputTokens" => output.to_i,
          "cacheReadTokens" => cache_read,
          "cacheWriteTokens" => cache_write,
          "totalCents" => otlp_value(attrs, "opencode.usage.cost_usd").to_f * 100
        },
        "conversationId" => otlp_value(attrs, "session.id"),
        "spanId" => span["spanId"],
        "source" => OTEL_SOURCE
      }.compact
    end

    # What the streamed events recorded, per OpenCode session.
    # A log comes as a Sessions::LogSource once the container has uploaded it itself, as on
    # every hosted session; the totals are one small JSON document, so it is read whole.
    def usage_totals(artifacts, path)
      content = artifacts.find { |name, _| File.fnmatch?(File.basename(path), File.basename(name.to_s)) }&.last
      Array(parse_json_array(content&.each_line&.to_a&.join)).filter_map { |row| usage_event(row)&.merge("conversationId" => row["id"]) }
    end

    def recorded_usage(usages)
      usages = usages.compact
      return nil if usages.empty?

      USAGE_FIELDS.index_with { |field| usages.sum { |usage| usage[field].to_f } }
    end

    def streamed_usage(terminal_session)
      events = Array(terminal_session.usage_statistic&.events_data).select { |event| event["source"] == OTEL_SOURCE }
      events.group_by { |event| event["conversationId"] }.transform_values do |group|
        USAGE_FIELDS.index_with { |field| group.sum { |event| event.dig("tokenUsage", field).to_f } }
      end
    end

    # The part of a session's totals the stream did not record, or nil when it recorded them all.
    def unstreamed_usage(total, streamed)
      return total if streamed.nil?

      usage = USAGE_FIELDS.to_h do |field|
        missing = [ total.dig("tokenUsage", field).to_f - streamed[field], 0 ].max
        [ field, field == "totalCents" ? missing : missing.round ]
      end
      return nil if usage.values.all?(&:zero?)

      total.merge("tokenUsage" => usage)
    end

    # OTLP/JSON carries a value as stringValue, intValue (a string), doubleValue or boolValue.
    def otlp_value(attributes, key)
      entry = Array(attributes).find { |a| a.is_a?(Hash) && a["key"] == key }
      value = entry&.dig("value")
      return nil unless value.is_a?(Hash)

      value["stringValue"] || value["intValue"] || value["doubleValue"] || value["boolValue"]
    end

    def usage_event(row)
      return nil unless row.is_a?(Hash) && row["tokens"].is_a?(Hash)

      tokens = row["tokens"]
      input = tokens["input"].to_i
      output = tokens["output"].to_i + tokens["reasoning"].to_i
      cache_read = tokens["cacheRead"].to_i
      cache_write = tokens["cacheWrite"].to_i
      return nil if (input + output + cache_read + cache_write).zero?

      model = row["model"].is_a?(Hash) ? [ row.dig("model", "providerID"), row.dig("model", "id") ].compact.join("/") : nil
      {
        "model" => model.presence || "unknown",
        "timestamp" => Time.zone.at(row["timeUpdated"].to_i / 1000.0).utc.iso8601,
        "tokenUsage" => {
          "inputTokens" => input,
          "outputTokens" => output,
          "cacheReadTokens" => cache_read,
          "cacheWriteTokens" => cache_write,
          "totalCents" => row["cost"].to_f * 100
        },
        "source" => USAGE_SOURCE
      }
    end
  end
end
