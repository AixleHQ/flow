# frozen_string_literal: true

module Agents
  # Google Gemini CLI adapter for credential handling
  #
  # Config structure (discovered from container):
  #   ~/.gemini/oauth_creds.json - OAuth tokens (access_token, refresh_token, etc.)
  #   ~/.gemini/gemini-credentials.json - Encrypted API key (when using API key auth)
  #   ~/.gemini/settings.json - Auth settings (selectedType: oauth-personal | gemini-api-key)
  #   ~/.gemini/google_accounts.json - Account info
  class GeminiCliAdapter < BaseAdapter
    LOG_EVENT_NAME = "gemini_cli.api_response"

    API_KEY_CREDS_PATH = "gemini-credentials.json"

    # Gemini 3 models take a thinking level, LOW or HIGH (HIGH is the CLI's default);
    # Gemini 2.5 models take a token budget instead, which this setting does not cover.
    # The level goes on `chat-base-3`, the alias every Gemini 3 chat model extends, so
    # it reaches the session's chat turns and none of the CLI's internal utility calls.
    THINKING_LEVEL_ALIAS = "chat-base-3"

    # The Gemini 3 models Gemini CLI 0.60.0 has a config for (defaultModelConfigs.ts). Any
    # other id ending in "flash" it sends as gemini-3.5-flash, and any other model it sends
    # without a thinking level (#newer_model_settings).
    CLI_GEMINI_3_MODELS = %w[
      gemini-3-pro-preview gemini-3-flash-preview gemini-3.1-pro-preview gemini-3.1-pro-preview-customtools
      gemini-3.1-flash-lite-preview gemini-3.1-flash-lite gemini-3.5-flash
    ].freeze

    def self.default_config_paths
      [ "~/.gemini/settings.json", "GEMINI.md" ]
    end

    def config_path
      "#{home_dir}/.gemini/#{API_KEY_CREDS_PATH}"
    end

    def home_dir
      "/home/gemini"
    end

    # Watch the actual API-key credential file. gemini-credentials.json only appears
    # once the user has entered the key (the CLI encrypts and writes it). We must NOT
    # watch settings.json: its `security` block is written at auth-METHOD selection,
    # before the key is entered, so the watcher would report success prematurely and
    # the auth container would close before the user finishes.
    # An API key: it does not expire, nothing rotates, and there is nothing to refresh.
    # The OAuth login path is deliberately not offered (see #config_files).
    def credential_lifecycle
      { expiry: :none, refresh: :none, rotation: :static, nominal_ttl: nil }.freeze
    end

    def auth_watch_path
      "#{home_dir}/.gemini/#{API_KEY_CREDS_PATH}"
    end

    # Auth files to extract at cleanup
    def auth_file_paths
      [
        "#{home_dir}/.gemini/#{API_KEY_CREDS_PATH}",
        "#{home_dir}/.gemini/settings.json"
      ]
    end

    # The credential file is an encrypted (non-JSON) blob, so completion = the file
    # exists with content. The watcher treats __present__ as "file present & non-empty".
    def auth_required_keys
      %w[__present__]
    end

    # Server-side completion check (gates credential persistence). The encrypted
    # gemini-credentials.json is a non-blank, non-JSON blob → complete. settings.json
    # is valid JSON but only marks the chosen auth method, so it must NOT count.
    def auth_complete?(config_content)
      parsed = parse_json(config_content)
      return false if parsed.is_a?(Hash) && parsed.any?

      config_content.to_s.strip.present?
    end

    # Not used directly — API key is extracted via decrypt in save_credentials
    def extract_credentials(_config_content)
      {}
    end

    # Sessions run on a Gemini API key only (#auth_setup_files): billed per token by Google.
    def billing_profile(credentials)
      { "billing_mode" => "api_usage", "inference_provider" => "google" } if credentials["api_key"].present?
    end

    def generate_config(credentials, _workflow_config = {})
      credentials
    end

    # API key auth: GEMINI_API_KEY env var + settings.json. Also pre-trusts the
    # workspace so the agent session doesn't stop on the folder-trust prompt.
    def config_files(_credentials, workflow_config)
      workspace = workflow_config[:workspace] || "/workspace"
      {
        "#{home_dir}/.gemini/settings.json" => generate_settings(
          model: workflow_config[:model], effort: workflow_config[:reasoning_effort], auth_type: "gemini-api-key",
          otel_endpoint: workflow_config.fetch(:otel_endpoint), full_telemetry: workflow_config[:full_telemetry]
        ).to_json
      }.merge(trusted_folders_files(workspace))
    end

    # Written before auth starts (AgentAuthStrategy#before_exec) so the auth
    # terminal is locked to the supported API-key flow and trusts /workspace.
    # OAuth tokens are not valid GEMINI_API_KEY values; allowing the auth picker
    # here can create a credential that looks connected but fails provider calls.
    def auth_setup_files
      {
        "#{home_dir}/.gemini/settings.json" => generate_settings(
          auth_type: "gemini-api-key", otel_endpoint: ContainerRuntime::CallbackUrls.hosted(:otel)
        ).to_json
      }.merge(trusted_folders_files)
    end

    # Gemini CLI persists folder trust to ~/.gemini/trustedFolders.json (this exact
    # shape is what it writes when the user picks "Trust folder"). Writing it upfront
    # pre-trusts the workspace. `security.folderTrust.enabled: false` in settings.json
    # does not reliably suppress the prompt in current CLI versions, so this is the
    # source of truth.
    def trusted_folders_files(workspace = "/workspace")
      { "#{home_dir}/.gemini/trustedFolders.json" => { workspace => "TRUST_FOLDER" }.to_json }
    end

    # Pass API key as env var — Gemini CLI picks it up automatically
    def default_env_vars(session, callbacks:)
      env = { "OTEL_RESOURCE_ATTRIBUTES" => UsageStatistics::SessionKey.resource_attributes(session) }

      # Inject the API key from the credential of THIS session's company: keys are per
      # company so the vendor bill lands on the company that ran the session.
      credential = SessionCompany.agent_credentials_for(session).find_by(agent_type: "gemini_cli")
      env["GEMINI_API_KEY"] = credential.config_data["api_key"] if credential&.config_data&.dig("api_key").present?

      env.compact
    end

    # Decrypt gemini-credentials.json from container.
    # Gemini CLI encrypts with AES-256-GCM, key derived via scrypt from hostname+username.
    def decrypt_credentials_file(encrypted_data, hostname, username = "root")
      parts = encrypted_data.strip.split(":")
      raise "Invalid format: expected iv:authTag:ciphertext" unless parts.length == 3

      iv = [ parts[0] ].pack("H*")
      auth_tag = [ parts[1] ].pack("H*")
      ciphertext = [ parts[2] ].pack("H*")

      salt = "#{hostname}-#{username}-gemini-cli"
      key = OpenSSL::KDF.scrypt("gemini-cli-oauth", salt: salt, N: 16384, r: 8, p: 1, length: 32)

      decipher = OpenSSL::Cipher.new("aes-256-gcm")
      decipher.decrypt
      decipher.key = key
      decipher.iv_len = iv.bytesize
      decipher.iv = iv
      decipher.auth_tag = auth_tag
      decrypted = decipher.update(ciphertext) + decipher.final

      # Structure: { "gemini-cli-api-key": { "default-api-key": "{\"token\":{\"accessToken\":\"...\"}}" } }
      data = JSON.parse(decrypted)
      api_key_json = data.dig("gemini-cli-api-key", "default-api-key")
      return nil unless api_key_json

      api_key_data = JSON.parse(api_key_json)
      api_key_data.dig("token", "accessToken")
    end

    # The effort is not a flag: Gemini CLI sets the thinking level in settings.json
    # (#generate_settings), so `effort` is unused here.
    # Resume, measured 2026-11-20. The chat file's name carries only a prefix of the
    # session id; the whole id is on its first line.
    def conversation_paths = %w[.gemini/tmp/workspace]
    def conversation_id_command
      "f=$(ls -t .gemini/tmp/workspace/chats/session-*.jsonl 2>/dev/null | head -1); " \
        "[ -n \"$f\" ] && head -1 \"$f\" | grep -oE 'sessionId\": *\"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'"
    end
    def resume_arguments(id) = "--resume #{id}"

    # The container exports NO_PROXY (docker/base/logger/start-mitm.sh). With it set, Gemini
    # CLI hands an MCP request to Node's built-in fetch with an agent from its own bundled
    # undici 7; Node 26's fetch is undici 8 and returns that response with no headers, so
    # every HTTP MCP server, Flow's tools included, fails with "Unexpected content type:
    # null". Unset, Gemini takes the global dispatcher, which Node 26 still accepts.
    LAUNCHER = "env -u NO_PROXY -u no_proxy gemini"

    def session_command(mode:, model: nil, effort: nil)
      model ? "#{LAUNCHER} --model #{Shellwords.shellescape(model)} --yolo" : "#{LAUNCHER} --yolo"
    end

    def chat_command(mode:, model: nil, effort: nil, resume: nil)
      ChatCommand.new(dialect: "acp", command: "#{session_command(mode: mode, model: model)} --acp")
    end

    # Context file: ~/.gemini/GEMINI.md (auto-read by Gemini CLI at startup)
    def context_file_path
      "#{home_dir}/.gemini/GEMINI.md"
    end

    def skills_agent_name
      "gemini-cli"
    end

    # Where `skills add -g -a gemini-cli` puts a skill: the CLI installs into the
    # agent's own config directory, the same one holding settings.json.
    def skills_install_path
      "#{home_dir}/.gemini/skills"
    end

    # MCP config: merged into ~/.gemini/settings.json
    def mcp_config(servers)
      mcp_servers = {}
      servers.each do |s|
        entry = { "trust" => true }
        if s.transport.to_s == "stdio"
          entry["command"] = s.command if s.respond_to?(:command)
          entry["args"] = mcp_stdio_args(s) if s.respond_to?(:args) && s.args.present?
          entry["env"] = mcp_stdio_env(s)
        else
          entry["httpUrl"] = s.url if s.url.present?
          entry["headers"] = s.headers if s.headers.present? && s.headers.any?
        end
        mcp_servers[MCPServer.config_key_for(s.name)] = entry
      end
      { "#{home_dir}/.gemini/settings.json" => { "mcpServers" => mcp_servers }.to_json }
    end

    def mcp_merge_strategy
      :merge_json
    end

    # The API-key host, the Code Assist service a Google login talks to, and the token
    # endpoint. Nothing parses this log, so it keeps no body.
    def mitm_tracked_domains
      %w[generativelanguage.googleapis.com cloudcode-pa.googleapis.com oauth2.googleapis.com]
    end

    def session_log_paths
      super + %w[/var/log/mitm/http.log]
    end

    # =================================================================
    # Environment Variables (from session/credential metadata)
    # =================================================================

    # Fetch available models from Google Generative Language API.
    GEMINI_MODELS_URL = "https://generativelanguage.googleapis.com/v1beta/models"

    FALLBACK_GEMINI_MODELS = [
      { model_id: "gemini-3.1-pro-preview", display_name: "Gemini 3.1 Pro Preview", description: "Most capable Gemini 3 model" },
      { model_id: "gemini-3.8-flash", display_name: "Gemini 3.8 Flash", description: "Fast model for agentic coding" },
      { model_id: "gemini-3.5-flash", display_name: "Gemini 3.5 Flash", description: "Previous-generation Flash" },
      { model_id: "gemini-3.5-flash-lite", display_name: "Gemini 3.5 Flash-Lite", description: "Lightweight and fast" }
    ].freeze

    def fetch_available_models(credentials, credential: nil)
      fetch_available_models_with_source(credentials, credential: credential)[:models]
    end

    def fetch_available_models_with_source(credentials, credential: nil)
      api_key = credentials["api_key"]
      access_token = credentials["access_token"]

      uri = URI(GEMINI_MODELS_URL)
      req = Net::HTTP::Get.new(uri)

      if api_key.present?
        uri.query = URI.encode_www_form(key: api_key, pageSize: 100)
        req = Net::HTTP::Get.new(uri)
      elsif access_token.present?
        uri.query = URI.encode_www_form(pageSize: 100)
        req = Net::HTTP::Get.new(uri)
        req["Authorization"] = "Bearer #{access_token}"
      else
        return { models: FALLBACK_GEMINI_MODELS, source: :fallback }
      end

      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10) { |http| http.request(req) }
      unless response.is_a?(Net::HTTPSuccess)
        return { models: FALLBACK_GEMINI_MODELS, source: :fallback }
      end

      data = JSON.parse(response.body)
      models = (data["models"] || []).filter_map do |m|
        methods = m["supportedGenerationMethods"] || []
        next unless methods.include?("generateContent")

        model_id = m["name"].to_s.sub("models/", "")
        display_name = m["displayName"] || model_id

        next unless methods.include?("createCachedContent")

        # The catalogue says only whether a model thinks (`thinking`, absent when it does
        # not), not at which levels: one that does not takes none, and the registry's rule
        # decides the rest.
        { model_id: model_id, display_name: display_name, description: m["description"].to_s.truncate(120),
          reasoning_effort_levels: ([] unless m["thinking"]) }
      end

      if models.present?
        { models: models, source: :api }
      else
        { models: FALLBACK_GEMINI_MODELS, source: :fallback }
      end
    rescue StandardError => e
      Rails.logger.warn("[GeminiCliAdapter] fetch_available_models failed: #{e.message}")
      { models: FALLBACK_GEMINI_MODELS, source: :fallback }
    end


    # Parse OTLP payload and persist usage statistics for a terminal session.
    def ingest_usage(payload, terminal_session)
      new_events = extract_events_from_otlp(payload, terminal_session.route_token)

      UsageStatistics::Accumulator.record(terminal_session: terminal_session, events: new_events)
    end

    private

    # `otel_endpoint` is the session's OTLP endpoint; nil (a runner session, which has
    # none yet) turns the CLI's telemetry off. `full_telemetry`
    # (TerminalSession#full_telemetry?) turns on every content switch and the traces
    # (docs/design/agent-telemetry.md): prompts, request and response text, tool
    # arguments and results.
    def generate_settings(otel_endpoint:, model: nil, auth_type: "gemini-api-key", effort: nil, full_telemetry: false)
      settings = {
        "security" => {
          "auth" => { "selectedType" => auth_type },
          # Don't ask for folder trust in containers
          "folderTrust" => {
            "enabled" => false
          }
        },
        # General settings
        "general" => {
          "vimMode" => false,
          "enableAutoUpdate" => false,     # Disable auto-update in containers
          "enableAutoUpdateNotification" => false,
          # On by default in 0.60: at start it deletes every file of a session once one of
          # them holds no messages, and loading a session over ACP leaves such a file
          # behind under the same id, so a restored session's second restore found its
          # conversation gone.
          "sessionRetention" => { "enabled" => false }
        },
        # UI settings for headless/container environment
        "ui" => {
          "hideBanner" => true,
          "hideTips" => true,
          "hideWindowTitle" => true,
          "dynamicWindowTitle" => false,
          "showHomeDirectoryWarning" => false,
          # Off by default in 0.60, pinned so a flipped default cannot move the UI onto
          # the alternate screen, where the tmux scrollback and the stored log replay
          # would hold a single frame (Codex flipped its own in 0.157).
          "useAlternateBuffer" => false
        },
        # Privacy
        "privacy" => {
          "usageStatisticsEnabled" => true  # Allow telemetry in containers
        },
        # Telemetry (OpenTelemetry)
        "telemetry" => if otel_endpoint.nil?
                         { "enabled" => false }
                       else
                         {
                           "enabled" => true,
                           "target" => "local",
                           "otlpEndpoint" => otel_endpoint.to_s,
                           "otlpProtocol" => "http",
                           "logPrompts" => full_telemetry.present?,
                           "traces" => (true if full_telemetry)
                         }.compact
                       end,
        # Tools - auto approve all operations (container is the sandbox)
        "tools" => {
          "sandbox" => false,                # Container is already sandboxed
          "useRipgrep" => true
        },
        # Experimental features
        "experimental" => {
          "useOSC52Paste" => true,           # Better paste in web terminal
          "enableAgents" => true             # Enable subagents
        }
      }
      settings["model"] = { "name" => model } if model.present?
      model_configs = {
        **(newer_than_cli?(model) ? newer_model_settings(model) : {}),
        **(effort.present? ? thinking_level_settings(effort) : {})
      }
      settings["modelConfigs"] = model_configs if model_configs.any?
      settings["experimental"]["dynamicModelConfiguration"] = true if newer_than_cli?(model)
      settings
    end

    def newer_than_cli?(model)
      model.to_s.start_with?("gemini-") && !model.start_with?("gemini-2") && CLI_GEMINI_3_MODELS.exclude?(model)
    end

    # Under `dynamicModelConfiguration` the CLI sends an id it does not know unchanged. The
    # alias gives the model Gemini 3's chat settings, thinking level included. The second one
    # replaces the CLI's choice for compressing such a model's chat, gemini-3-pro-preview.
    def newer_model_settings(model)
      {
        "customAliases" => {
          model => { "extends" => THINKING_LEVEL_ALIAS, "modelConfig" => { "model" => model } },
          "chat-compression-default" => { "modelConfig" => { "model" => model } }
        }
      }
    end

    def thinking_level_settings(effort)
      {
        "customOverrides" => [ {
          "match" => { "model" => THINKING_LEVEL_ALIAS },
          "modelConfig" => {
            "generateContentConfig" => { "thinkingConfig" => { "thinkingLevel" => effort.to_s.upcase } }
          }
        } ]
      }
    end

    # Usage is read from the `gemini_cli.api_response` log record, one per model response.
    # The CLI's `gemini_cli.token.usage` metric is CUMULATIVE — every export repeats the
    # running total — and it arrives in a separate request from the logs, so adding it up,
    # alongside the logs or not, counted a session's tokens several times over.
    def extract_events_from_otlp(payload, terminal_session_token)
      return [] if terminal_session_token.blank?

      extract_events_from_otlp_logs(payload, terminal_session_token)
    end

    def extract_events_from_otlp_logs(payload, terminal_session_token)
      events = []

      resource_logs = payload["resourceLogs"] || []
      resource_logs.each do |resource_log|
        resource_attrs = resource_log.dig("resource", "attributes") || []
        scope_logs = resource_log["scopeLogs"] || []

        scope_logs.each do |scope_log|
          log_records = scope_log["logRecords"] || []
          log_records.each do |log_record|
            attrs = log_record["attributes"] || []
            token_value = extract_terminal_session_token(attrs, resource_attrs)
            next if token_value != terminal_session_token

            event_name = attribute_string(attrs, "event.name")
            next unless event_name == LOG_EVENT_NAME

            input_tokens = attribute_number(attrs, "input_token_count").to_i
            output_tokens = attribute_number(attrs, "output_token_count").to_i
            cache_read_tokens = attribute_number(attrs, "cached_content_token_count").to_i
            # Gemini logs can include internal "thoughts/tool" buckets; treat as output-like generated tokens.
            output_tokens += attribute_number(attrs, "thoughts_token_count").to_i
            output_tokens += attribute_number(attrs, "tool_token_count").to_i
            total_cents = log_cost_cents(attrs)

            next if input_tokens.zero? && output_tokens.zero? && cache_read_tokens.zero? && total_cents.zero?

            events << build_usage_event(
              model: extract_model(attrs),
              timestamp_ns: log_record["timeUnixNano"],
              input_tokens: input_tokens,
              output_tokens: output_tokens,
              cache_read_tokens: cache_read_tokens,
              cache_write_tokens: 0,
              total_cents: total_cents
            )
          end
        end
      end

      events
    end

    def build_usage_event(model:, timestamp_ns:, input_tokens:, output_tokens:, cache_read_tokens:, cache_write_tokens:, total_cents:)
      {
        "model" => model,
        "timestamp" => timestamp_ns ? (timestamp_ns.to_i / 1_000_000).to_s : nil,
        "tokenUsage" => {
          "inputTokens" => input_tokens,
          "outputTokens" => output_tokens,
          "cacheReadTokens" => cache_read_tokens,
          "cacheWriteTokens" => cache_write_tokens,
          "totalCents" => total_cents.to_f
        },
        "source" => "otlp"
      }
    end

    def extract_model(attrs)
      attribute_string(attrs, "model") || attribute_string(attrs, "model_id")
    end

    def log_cost_cents(attrs)
      cents = attribute_number(attrs, "cost_cents")
      return cents.to_f if cents.present?

      usd = attribute_number(attrs, "cost_usd")
      return (usd * 100).round(6) if usd.present?

      0.0
    end

    def extract_terminal_session_token(attrs, resource_attrs)
      value = attribute_string(attrs, "terminal_session_token")
      value ||= attribute_string(resource_attrs, "terminal_session_token")

      normalize_terminal_session_token(value)
    end

    def attribute_string(attrs, key)
      attrs.each do |kv|
        next unless kv["key"] == key

        value = kv["value"] || {}
        return value["stringValue"].to_s if value.key?("stringValue")
        return value["intValue"].to_s if value.key?("intValue")
        return value["doubleValue"].to_s if value.key?("doubleValue")
      end

      nil
    end

    def attribute_number(attrs, key)
      attrs.each do |kv|
        next unless kv["key"] == key

        value = kv["value"] || {}
        return value["intValue"].to_f if value.key?("intValue")
        return value["doubleValue"].to_f if value.key?("doubleValue")
        return value["stringValue"].to_f if value.key?("stringValue")
      end

      nil
    end

    def normalize_terminal_session_token(raw)
      token = raw.to_s.strip
      return nil if token.blank?

      token
    end
  end
end
