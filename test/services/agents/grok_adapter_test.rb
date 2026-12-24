# frozen_string_literal: true

require "test_helper"

module Agents
  class GrokAdapterTest < ActiveSupport::TestCase
    setup do
      @adapter = GrokAdapter.new
      @company = create(:company)
      @user = create(:user, :admin, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @session = create(:terminal_session, :running, user: @user, project: @project, agent_type: "grok")
    end

    # A real auth.json is a map of auth scope => entry, keyed by issuer, with the
    # bearer token under "key".
    def oauth_auth_json(expires_at: nil)
      entry = { "key" => "grok-session-token", "token_type" => "Bearer" }
      entry["expires_at"] = expires_at if expires_at
      { GrokAdapter::OAUTH_SCOPE => entry }.to_json
    end

    def api_key_auth_json(key = "xai-test-key")
      { GrokAdapter::API_KEY_SCOPE => { "key" => key } }.to_json
    end

    # == Paths ==

    test "config_path is auth.json in the grok home" do
      assert_equal "/home/grok/.grok/auth.json", @adapter.config_path
    end

    test "home_dir returns grok home" do
      assert_equal "/home/grok", @adapter.home_dir
    end

    test "auth_watch_path and auth_file_paths both point at auth.json" do
      assert_equal "/home/grok/.grok/auth.json", @adapter.auth_watch_path
      assert_equal [ "/home/grok/.grok/auth.json" ], @adapter.auth_file_paths
    end

    test "context file is a home-level rule file so /workspace stays clean" do
      assert_equal "/home/grok/.grok/rules/aixle-session-context.md", @adapter.context_file_path
    end

    test "skills install into the directory the skills CLI uses for the grok agent" do
      assert_equal "grok", @adapter.skills_agent_name
      assert_equal "/home/grok/.grok/skills", @adapter.skills_install_path
    end

    # == Auth completion ==

    # auth.json's keys are issuer URLs full of dots, which the watcher's dotted-path
    # lookup cannot address — hence the existence sentinel, with the real check server-side.
    test "auth_required_keys uses the existence sentinel" do
      assert_equal %w[__present__], @adapter.auth_required_keys
    end

    test "auth_complete? is true once a scope entry carries a token" do
      assert @adapter.auth_complete?(oauth_auth_json)
      assert @adapter.auth_complete?(api_key_auth_json)
    end

    test "auth_complete? is false for blank, non-JSON, or tokenless content" do
      refute @adapter.auth_complete?("")
      refute @adapter.auth_complete?("   ")
      refute @adapter.auth_complete?("not json at all")
      refute @adapter.auth_complete?("{}")
      refute @adapter.auth_complete?({ GrokAdapter::OAUTH_SCOPE => { "token_type" => "Bearer" } }.to_json)
      refute @adapter.auth_complete?({ GrokAdapter::OAUTH_SCOPE => { "key" => "" } }.to_json)
    end

    # == Credential extraction ==

    test "extract_credentials keeps the scope map so it can be written back verbatim" do
      credentials = @adapter.extract_credentials(oauth_auth_json)

      assert_equal({ "key" => "grok-session-token", "token_type" => "Bearer" },
                   credentials.dig("auth", GrokAdapter::OAUTH_SCOPE))
      assert_nil credentials["api_key"]
    end

    test "extract_credentials lifts an API-key login out as a flat api_key" do
      credentials = @adapter.extract_credentials(api_key_auth_json)

      assert_equal "xai-test-key", credentials["api_key"]
      assert_equal "xai-test-key", credentials.dig("auth", GrokAdapter::API_KEY_SCOPE, "key")
    end

    test "extract_credentials drops scope entries with no token" do
      content = {
        GrokAdapter::OAUTH_SCOPE => { "key" => "real" },
        "https://legacy.example/scope" => { "token_type" => "Bearer" }
      }.to_json

      assert_equal [ GrokAdapter::OAUTH_SCOPE ], @adapter.extract_credentials(content)["auth"].keys
    end

    test "extract_credentials returns an empty hash when nothing was captured" do
      assert_equal({}, @adapter.extract_credentials("{}"))
    end

    # == Config files ==

    test "config_files writes auth.json plus a config.toml that pre-answers every prompt" do
      files = @adapter.config_files(@adapter.extract_credentials(oauth_auth_json))

      assert_equal({ GrokAdapter::OAUTH_SCOPE => { "key" => "grok-session-token", "token_type" => "Bearer" } },
                   JSON.parse(files["/home/grok/.grok/auth.json"]))

      toml = files["/home/grok/.grok/config.toml"]
      assert_match(/permission_mode = "always-approve"/, toml)
      assert_match(/\[folder_trust\]\nenabled = false/, toml)
      assert_match(/auto_update = false/, toml)
      assert_match(/telemetry = false/, toml)
      assert_match(/login_dpop = false\nlogin_dpop_upgrade = false/, toml)
      refute_match(/\[models\]/, toml)
    end

    test "config_files pins the session model in config.toml when one is requested" do
      toml = @adapter.config_files({ "auth" => {} }, { model: "grok-4.6" })["/home/grok/.grok/config.toml"]

      assert_match(/\[models\]\ndefault = "grok-4\.6"/, toml)
    end

    test "config_files omits auth.json when the credential holds no scopes" do
      files = @adapter.config_files({})

      refute_includes files.keys, "/home/grok/.grok/auth.json"
      assert_includes files.keys, "/home/grok/.grok/config.toml"
    end

    # The login terminal gets the same non-blocking settings, minus any model pin —
    # there is no credential yet to pin one against.
    test "auth_setup_files seeds config.toml before the login flow starts" do
      files = @adapter.auth_setup_files

      assert_equal [ "/home/grok/.grok/config.toml" ], files.keys
      assert_match(/auto_update = false/, files["/home/grok/.grok/config.toml"])
      refute_match(/\[models\]/, files["/home/grok/.grok/config.toml"])
    end

    # == Session command ==

    test "session_command runs the CLI in scrollback mode, always approving" do
      assert_equal "grok --yolo --minimal", @adapter.session_command(mode: "interactive")
      assert_equal "grok --yolo --minimal", @adapter.session_command(mode: "non_interactive")
    end

    test "session_command passes the reasoning effort as --reasoning-effort" do
      assert_equal "grok --yolo --minimal --model grok-4.7 --reasoning-effort xhigh",
                   @adapter.session_command(mode: "interactive", model: "grok-4.7", effort: "xhigh")
      assert_equal "grok --yolo --minimal", @adapter.session_command(mode: "non_interactive", effort: nil)
    end

    test "session_command shell-escapes the requested model" do
      assert_equal "grok --yolo --minimal --model grok\\ 4.5\\;rm",
                   @adapter.session_command(mode: "interactive", model: "grok 4.5;rm")
    end

    # Task #324: an unknown model id only gets a notice on screen, and the session runs the
    # default model, so SessionService checks the model before launch.
    test "the model is checked before launch" do
      assert_predicate @adapter, :runs_default_model_for_unknown?
    end

    # == Environment ==

    # API keys are per company so the vendor bill lands on the company that ran the
    # session. Injecting another company's key would spend its quota here.
    test "default_env_vars injects the API key of the session's company only" do
      other_company = create(:company)
      create(:company_membership, user: @user, company: other_company)
      create(:agent_credential, user: @user, company: other_company, agent_type: "grok",
                                config_data: { "api_key" => "other-tenant-key" })

      assert_nil @adapter.default_env_vars(@session, callbacks: hosted_callbacks)["XAI_API_KEY"]

      create(:agent_credential, user: @user, company: @company, agent_type: "grok",
                                config_data: { "api_key" => "mine" })

      assert_equal "mine", @adapter.default_env_vars(@session, callbacks: hosted_callbacks)["XAI_API_KEY"]
    end

    # Both inference routes must be tracked: api.x.ai for an API-key login and
    # cli-chat-proxy.grok.com for the default signed-in (device-code/OAuth) login.
    # Tracking x.ai alone leaves every OAuth session with no usage at all.
    test "the proxy tracks both the x.ai and grok.com traffic" do
      assert_equal "x.ai,grok.com", @adapter.mitm_env["MITM_TRACKED_DOMAINS"]
      assert_equal [ "x.ai", "grok.com" ], @adapter.mitm_tracked_domains
      assert_includes @adapter.session_log_paths, "/var/log/mitm/http.log"
    end

    # The CLI ignores OTEL_RESOURCE_ATTRIBUTES; otlp-ingest turns these headers into the
    # resource attributes UsageStatisticsService checks.
    test "default_env_vars exports the CLI's own telemetry with full telemetry, naming the session in headers" do
      @session.stubs(:full_telemetry?).returns(true)
      env = @adapter.default_env_vars(@session, callbacks: hosted_callbacks)

      assert_equal "1", env["GROK_EXTERNAL_OTEL"]
      assert_equal ContainerRuntime::CallbackUrls.hosted(:otel), env["OTEL_EXPORTER_OTLP_ENDPOINT"]
      headers = env["OTEL_EXPORTER_OTLP_HEADERS"].split(",").to_h { |pair| pair.split("=", 2) }
      assert_equal @session.route_token, headers["X-Aixle-Session-Token"]
      assert UsageStatistics::SessionKey.valid?(@session.route_token, headers["X-Aixle-Session-Key"])
      assert_equal %w[1 1 1], env.values_at("OTEL_LOG_USER_PROMPTS", "OTEL_LOG_TOOL_DETAILS", "OTEL_LOG_TOOL_CONTENT")
    end

    test "a session without full telemetry or without a collector exports no telemetry" do
      plain_env = @adapter.default_env_vars(@session, callbacks: hosted_callbacks)
      @session.stubs(:full_telemetry?).returns(true)
      runner_env = @adapter.default_env_vars(@session, callbacks: hosted_callbacks.merge(otel: nil))

      assert_empty plain_env.keys.grep(/OTEL/)
      assert_empty runner_env.keys.grep(/OTEL/)
    end

    # XAI_API_KEY outranks a stored session token in the CLI's own credential
    # resolution, so a stray key would silently bill a different xAI account.
    test "conflicting_env_keys drops a stray API key unless the credential is an API-key login" do
      assert_equal %w[XAI_API_KEY], @adapter.conflicting_env_keys(@adapter.extract_credentials(oauth_auth_json))
      assert_equal [], @adapter.conflicting_env_keys(@adapter.extract_credentials(api_key_auth_json))
    end

    # == Token expiry ==

    test "token_expires_at reads the soonest scope expiry in every plausible format" do
      iso = "2026-08-14T12:00:00Z"
      expected = Time.zone.parse(iso).to_i * 1000

      assert_equal expected, @adapter.token_expires_at(@adapter.extract_credentials(oauth_auth_json(expires_at: iso)))
      assert_equal expected, @adapter.token_expires_at(@adapter.extract_credentials(oauth_auth_json(expires_at: expected / 1000)))
      assert_equal expected, @adapter.token_expires_at(@adapter.extract_credentials(oauth_auth_json(expires_at: expected)))
    end

    test "token_expires_at takes the soonest expiry across scopes" do
      soon = Time.zone.parse("2026-08-14T12:00:00Z").to_i
      later = Time.zone.parse("2026-09-14T12:00:00Z").to_i
      credentials = { "auth" => {
        "scope-a" => { "key" => "a", "expires_at" => later },
        "scope-b" => { "key" => "b", "expires_at" => soon }
      } }

      assert_equal soon * 1000, @adapter.token_expires_at(credentials)
    end

    # An absent or unrecognisable expiry must degrade to "no expiry known" rather than
    # to a bogus value that would make AgentCredential.not_expired skip a working credential.
    test "token_expires_at is nil when no scope carries a usable expiry" do
      assert_nil @adapter.token_expires_at(@adapter.extract_credentials(oauth_auth_json))
      assert_nil @adapter.token_expires_at({ "auth" => { "s" => { "key" => "k", "expires_at" => "whenever" } } })
      assert_nil @adapter.token_expires_at({})
      assert_nil @adapter.token_expires_at(nil)
    end

    # == Server-side refresh ==
    #
    # Shape read off production credentials: an OIDC entry keyed "<issuer>::<client id>",
    # its `key` the auth.x.ai access token, with the refresh token beside it.

    XAI_CLIENT_ID = "b1a00492-073a-47ea-816f-4c329264a828"
    XAI_SCOPE = "https://auth.x.ai::#{XAI_CLIENT_ID}".freeze

    def oidc_credential(refresh_token: "rt-1", scope: XAI_SCOPE, expires_at: 5.minutes.from_now)
      create(:agent_credential, :grok, user: @user, config_data: { "auth" => { scope => {
        "key" => "at-old", "auth_mode" => "oidc", "oidc_issuer" => "https://auth.x.ai",
        "refresh_token" => refresh_token, "expires_at" => expires_at.utc.iso8601(9)
      }.compact } })
    end

    test "refresh! renews an OIDC login against auth.x.ai as the CLI's public client" do
      credential = oidc_credential
      request = stub_request(:post, GrokAdapter::XAI_TOKEN_URL)
        .with(body: { grant_type: "refresh_token", client_id: XAI_CLIENT_ID, refresh_token: "rt-1" })
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { access_token: "at-new", refresh_token: "rt-2", expires_in: 21_600, token_type: "Bearer" }.to_json)

      assert_equal :refreshed, @adapter.refresh!(credential)[:status]

      assert_requested request
      entry = credential.reload.config_data.dig("auth", XAI_SCOPE)
      assert_equal "at-new", entry["key"]
      assert_equal "rt-2", entry["refresh_token"]
      assert_in_delta 6.hours.from_now.to_i, Time.zone.parse(entry["expires_at"]).to_i, 5
      assert_equal "oidc", entry["auth_mode"]
    end

    test "refresh! gives up on a silent token endpoint after 5 s to connect and 15 s to answer" do
      credential = oidc_credential
      response = Net::HTTPOK.new("1.1", "200", "OK")
      response.stubs(:body).returns({ access_token: "at-new", expires_in: 3600 }.to_json)
      options = nil
      start = lambda do |*_address, **given, &_block|
        options = given
        response
      end

      Net::HTTP.stub(:start, start) { assert_equal :refreshed, @adapter.refresh!(credential)[:status] }

      assert_equal [ 5, 15 ], options.values_at(:open_timeout, :read_timeout)
    end

    test "refresh! keeps the stored refresh token when the server does not rotate it" do
      credential = oidc_credential
      stub_request(:post, GrokAdapter::XAI_TOKEN_URL)
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { access_token: "at-new", expires_in: 21_600 }.to_json)

      @adapter.refresh!(credential)

      assert_equal "rt-1", credential.reload.config_data.dig("auth", XAI_SCOPE, "refresh_token")
    end

    test "refresh! treats a rejected refresh token as permanent" do
      credential = oidc_credential
      stub_request(:post, GrokAdapter::XAI_TOKEN_URL)
        .to_return(status: 400, headers: { "Content-Type" => "application/json" },
                   body: { error: "invalid_grant", error_description: "Invalid or unknown refresh token" }.to_json)

      result = @adapter.refresh!(credential)

      assert_equal :error, result[:status]
      assert result[:permanent]
      assert_equal "at-old", credential.reload.config_data.dig("auth", XAI_SCOPE, "key")
    end

    test "refresh! never posts a refresh token to an issuer other than auth.x.ai" do
      credential = oidc_credential(scope: "https://evil.example::#{XAI_CLIENT_ID}")

      result = @adapter.refresh!(credential)

      assert_equal :error, result[:status]
      assert result[:permanent]
      assert_not_requested :post, /evil\.example/
    end

    test "refresh! has nothing to do for an API-key login" do
      credential = create(:agent_credential, :grok, user: @user,
                                                   config_data: @adapter.extract_credentials(api_key_auth_json))

      assert_equal :not_needed, @adapter.refresh!(credential)[:status]
    end

    # == MCP ==

    test "mcp_config emits a TOML table per server, keyed by transport" do
      servers = [
        OpenStruct.new(name: "aixle-tools", transport: "http", url: "https://mcp.example/mcp",
                       headers: { "Authorization" => "Bearer secret" }),
        OpenStruct.new(name: "playwright", transport: "stdio", command: "npx",
                       args: [ "@playwright/mcp@latest", "--headless" ])
      ]

      toml = @adapter.mcp_config(servers)["/home/grok/.grok/config.toml"]

      assert_match(/\[mcp_servers\."aixle-tools"\]/, toml)
      assert_match(%r{url = "https://mcp\.example/mcp"}, toml)
      assert_match(/headers = \{ "Authorization" = "Bearer secret" \}/, toml)
      assert_match(/\[mcp_servers\."playwright"\]/, toml)
      assert_match(/command = "npx"/, toml)
      assert_equal :append_toml, @adapter.mcp_merge_strategy
    end

    test "mcp_config pins the Playwright MCP command to the baked version (task #340)" do
      servers = [
        OpenStruct.new(name: "playwright", transport: "stdio",
                       command: "npx", args: [ "@playwright/mcp@latest", "--headless" ])
      ]

      toml = @adapter.mcp_config(servers)["/home/grok/.grok/config.toml"]

      assert_match(/args = \["@playwright\/mcp@#{Regexp.escape(BaseAdapter::PLAYWRIGHT_MCP_VERSION)}", "--headless"\]/, toml)
      refute_match(/@playwright\/mcp@latest/, toml)
      assert_match(/"PLAYWRIGHT_BROWSERS_PATH" = "\/opt\/playwright-browsers"/, toml)
    end

    # The table key is the same protocol key every other runtime writes, so a server's
    # tool namespace does not change with the runtime.
    test "mcp_config keys tables by the shared MCP protocol key" do
      servers = [ OpenStruct.new(name: "Aixle Tools", transport: "http", url: "https://x/mcp", headers: {}) ]

      toml = @adapter.mcp_config(servers)["/home/grok/.grok/config.toml"]

      assert_match(/\[mcp_servers\."aixle_tools"\]/, toml)
    end

    # A quote or backslash in a header value must not break out of the TOML string.
    test "mcp_config escapes TOML string values" do
      servers = [ OpenStruct.new(name: "tavily", transport: "http", url: "https://x/mcp",
                                 headers: { 'X-Ta"g' => 'a\\b"c' }) ]

      toml = @adapter.mcp_config(servers)["/home/grok/.grok/config.toml"]

      assert_includes toml, 'headers = { "X-Ta\\"g" = "a\\\\b\\"c" }'
    end

    # == Models ==

    test "fetch_available_models maps the xAI catalogue into picker entries" do
      stub_request(:get, GrokAdapter::MODELS_URL)
        .with(headers: { "Authorization" => "Bearer xai-test-key" })
        .to_return(
          status: 200,
          body: {
            models: [
              { id: "grok-4.5", input_modalities: %w[text image], max_prompt_length: 500_000 },
              { id: "grok-code-fast-1", input_modalities: %w[text], max_prompt_length: 256_000 }
            ]
          }.to_json,
          headers: { "Content-Type" => "application/json" }
        )

      result = @adapter.fetch_available_models_with_source(@adapter.extract_credentials(api_key_auth_json))

      assert_equal :api, result[:source]
      assert_equal %w[grok-4.5 grok-code-fast-1], result[:models].map { |m| m[:model_id] }
      assert_equal "input: text, image · context: 500000 tokens", result[:models].first[:description]
    end

    # Task #324: the public catalogue answers a signed-in account without API credits with
    # 403, and the pickers then offered models the CLI did not know.
    test "fetch_available_models reads a signed-in account's models from the CLI's own proxy" do
      stub = stub_request(:get, Grok::Api::MODELS_URL)
             .with(headers: { "Authorization" => "Bearer grok-session-token", "X-XAI-Token-Auth" => "xai-grok-cli" })
             .to_return(status: 200, body: { object: "list", data: [
               { id: "grok-4.7", name: "Grok 4.7", description: "SpaceXAI's latest frontier model",
                 supports_reasoning_effort: true,
                 reasoning_efforts: [ { id: "xhigh", value: "xhigh" }, { id: "high", value: "high", default: true } ] },
               { id: "grok-code-fast-1", supports_reasoning_effort: false }
             ] }.to_json)

      result = @adapter.fetch_available_models_with_source(@adapter.extract_credentials(oauth_auth_json))

      assert_requested stub
      assert_not_requested :get, GrokAdapter::MODELS_URL
      assert_equal :api, result[:source]
      assert_equal [ { model_id: "grok-4.7", display_name: "grok-4.7", description: "SpaceXAI's latest frontier model",
                       reasoning_effort_levels: %w[xhigh high] },
                     { model_id: "grok-code-fast-1", display_name: "grok-code-fast-1", description: "",
                       reasoning_effort_levels: [] } ],
                   result[:models]
    end

    test "fetch_available_models falls back when the CLI's proxy refuses a signed-in account" do
      stub_request(:get, Grok::Api::MODELS_URL).to_return(status: 401, body: "")

      result = @adapter.fetch_available_models_with_source(@adapter.extract_credentials(oauth_auth_json))

      assert_equal :fallback, result[:source]
    end

    test "fetch_available_models falls back to the pinned list when the catalogue is unavailable" do
      stub_request(:get, GrokAdapter::MODELS_URL).to_return(status: 401, body: "")

      result = @adapter.fetch_available_models_with_source(@adapter.extract_credentials(api_key_auth_json))

      assert_equal :fallback, result[:source]
      assert_equal GrokAdapter::FALLBACK_MODELS, result[:models]
    end

    test "fetch_available_models falls back without calling out when there is no credential" do
      assert_equal GrokAdapter::FALLBACK_MODELS, @adapter.fetch_available_models({})
    end

    # == Usage ==

    def mitm_line(body, host: "api.x.ai", path: "/v1/chat/completions", direction: "response",
                  ts: "2026-08-14T12:00:00.000000Z")
      { _source: "http2-logger", direction: direction, host: host, path: path,
        status_code: 200, ts: ts, body: body }.to_json
    end

    # What the signed-in path logs: an SSE stream whose `usage` object only appears in the
    # final chunk, preceded by content chunks that carry none. The logged body may also be
    # a truncated tail, which is why the counts are matched by pattern.
    def streamed_completion_body(model: "grok-4.5")
      chunks = [
        { id: "chatcmpl-1", object: "chat.completion.chunk", model: model,
          choices: [ { index: 0, delta: { content: "Hello" } } ] },
        { id: "chatcmpl-1", object: "chat.completion.chunk", model: model,
          choices: [ { index: 0, delta: {}, finish_reason: "stop" } ],
          usage: {
            prompt_tokens: 2_048,
            completion_tokens: 512,
            total_tokens: 2_560,
            prompt_tokens_details: { cached_tokens: 1_024 },
            completion_tokens_details: { reasoning_tokens: 128 }
          } }
      ]

      "#{chunks.map { |chunk| "data: #{chunk.to_json}" }.join("\n\n")}\n\ndata: [DONE]\n\n"
    end

    def chat_completion_body(model: "grok-4.5", prompt: 1_000, completion: 200, cached: 400, reasoning: 50)
      {
        model: model,
        usage: {
          prompt_tokens: prompt,
          completion_tokens: completion,
          total_tokens: prompt + completion,
          prompt_tokens_details: { cached_tokens: cached },
          completion_tokens_details: { reasoning_tokens: reasoning }
        }
      }.to_json
    end

    test "collect_usage records the token breakdown from the MITM log" do
      stub_request(:get, GrokAdapter::MODELS_URL).to_return(status: 401, body: "")

      @adapter.collect_usage(@session, { "logs/http.log" => "#{mitm_line(chat_completion_body)}\n" })

      # The 400 cached tokens are counted apart from the 1_000 the API reports as input.
      stat = @session.reload.usage_statistic
      assert_equal 600, stat.input_tokens
      assert_equal 200, stat.output_tokens
      assert_equal 400, stat.cache_read_tokens
      assert_equal 0, stat.cache_write_tokens
      assert_equal [ "grok-4.5" ], stat.models
      assert_equal "mitm", stat.source
      assert_equal 1, stat.events_count
      assert_equal 50, stat.events_data.first.dig("tokenUsage", "reasoningTokens")
    end

    # The log is a String only while it is small enough to have come through this process.
    # A container that uploaded its own hands back a Sessions::LogSource, and the parser
    # must not be able to tell — it was always written against `each_line`.
    test "collect_usage reads a streamed log exactly as it reads a String" do
      stub_request(:get, GrokAdapter::MODELS_URL).to_return(status: 401, body: "")
      content = "#{mitm_line(chat_completion_body)}\n"
      io = StringIO.new(content)
      io.define_singleton_method(:original_filename) { "http.log" }
      stored = SessionLog.create!(terminal_session: @session, name: "http.log", file: io,
                                  file_size: content.bytesize, content_type: "text/plain")

      @adapter.collect_usage(@session, {
        "logs/http.log" => Sessions::LogSource.new(stored.file, size: content.bytesize)
      })

      stat = @session.reload.usage_statistic
      assert_equal 600, stat.input_tokens
      assert_equal 200, stat.output_tokens
      assert_equal [ "grok-4.5" ], stat.models
    end

    # The Responses API reports the same counts under different names; a build that
    # speaks it must not silently record zero usage.
    test "collect_usage understands the Responses API field names too" do
      stub_request(:get, GrokAdapter::MODELS_URL).to_return(status: 401, body: "")
      body = { model: "grok-4.6", usage: { input_tokens: 12, output_tokens: 7, total_tokens: 19 } }.to_json

      @adapter.collect_usage(@session, { "logs/http.log" => "#{mitm_line(body)}\n" })

      stat = @session.reload.usage_statistic
      assert_equal 12, stat.input_tokens
      assert_equal 7, stat.output_tokens
    end

    # The default login is device-code/OAuth, and xAI routes a signed-in session's
    # inference through cli-chat-proxy.grok.com rather than api.x.ai. The proxy streams
    # the answer, so `usage` arrives in the final SSE chunk of a possibly truncated body.
    # This is the primary path: if it records nothing, ordinary sessions report no usage.
    test "collect_usage records the OAuth path's streamed usage from the grok.com proxy" do
      stub_request(:get, Grok::Api::MODELS_URL).to_return(status: 401, body: "")
      create(:agent_credential, user: @user, company: @company, agent_type: "grok",
                                config_data: @adapter.extract_credentials(oauth_auth_json))

      log = mitm_line(streamed_completion_body, host: "cli-chat-proxy.grok.com",
                                                path: "/v1/chat/completions")
      @adapter.collect_usage(@session, { "logs/http.log" => "#{log}\n" })

      stat = @session.reload.usage_statistic
      assert_equal 1_024, stat.input_tokens
      assert_equal 512, stat.output_tokens
      assert_equal 1_024, stat.cache_read_tokens
      assert_equal [ "grok-4.5" ], stat.models
      assert_equal 1, stat.events_count
      assert_equal 128, stat.events_data.first.dig("tokenUsage", "reasoningTokens")
    end

    # A bare suffix test on the host would accept a lookalike domain as vendor traffic.
    test "collect_usage accepts the tracked domains and their subdomains, and nothing else" do
      assert_equal %w[x.ai grok.com], @adapter.mitm_tracked_domains

      accepted = %w[x.ai api.x.ai grok.com cli-chat-proxy.grok.com CLI-Chat-Proxy.Grok.com]
      rejected = %w[phishx.ai notgrok.com grok.com.evil.example api.x.ai.attacker.test]

      @adapter.collect_usage(
        @session,
        { "logs/http.log" => accepted.map { |host| mitm_line(chat_completion_body, host: host) }.join("\n") }
      )
      assert_equal accepted.size, @session.reload.usage_statistic.events_count

      other_session = create(:terminal_session, :running, user: @user, project: @project, agent_type: "grok")
      @adapter.collect_usage(
        other_session,
        { "logs/http.log" => rejected.map { |host| mitm_line(chat_completion_body, host: host) }.join("\n") }
      )
      assert_nil other_session.reload.usage_statistic
    end

    test "collect_usage skips request entries and other hosts" do
      log = [
        mitm_line(chat_completion_body, direction: "request"),
        mitm_line(chat_completion_body(prompt: 999), host: "api.openai.com"),
        "not json",
        mitm_line({ model: "grok-4.5", choices: [] }.to_json)
      ].join("\n")

      @adapter.collect_usage(@session, { "logs/http.log" => log })

      assert_nil @session.reload.usage_statistic
    end

    test "collect_usage records nothing when there is no MITM log" do
      @adapter.collect_usage(@session, {})

      assert_nil @session.reload.usage_statistic
    end

    # xAI quotes per-token prices in cents per 10^8 tokens, priced separately for
    # uncached input, cached input, and output.
    test "collect_usage prices usage from the xAI catalogue" do
      stub_request(:get, GrokAdapter::MODELS_URL).to_return(
        status: 200,
        body: {
          models: [ {
            id: "grok-build-0.1",
            aliases: [ "grok-code-fast-1" ],
            prompt_text_token_price: 10_000,
            cached_prompt_text_token_price: 2_000,
            completion_text_token_price: 20_000
          } ]
        }.to_json
      )
      create(:agent_credential, user: @user, company: @company, agent_type: "grok",
                                config_data: { "api_key" => "xai-test-key" })

      log = mitm_line(chat_completion_body(model: "grok-code-fast-1", prompt: 1_000_000,
                                           completion: 100_000, cached: 200_000, reasoning: 0))
      @adapter.collect_usage(@session, { "logs/http.log" => "#{log}\n" })

      # 800_000 uncached * 10_000 + 200_000 cached * 2_000 + 100_000 output * 20_000, / 1e8
      expected_cents = ((800_000 * 10_000) + (200_000 * 2_000) + (100_000 * 20_000)) / 100_000_000.0
      stat = @session.reload.usage_statistic
      assert_equal BigDecimal(expected_cents.to_s), stat.total_cents_precise
      assert_equal expected_cents.ceil, stat.cost_cents
    end

    test "collect_usage still records tokens when the price sheet is unavailable" do
      stub_request(:get, GrokAdapter::MODELS_URL).to_return(status: 500, body: "")

      @adapter.collect_usage(@session, { "logs/http.log" => "#{mitm_line(chat_completion_body)}\n" })

      stat = @session.reload.usage_statistic
      assert_equal 600, stat.input_tokens
      assert_equal 0, stat.cost_cents
    end

    # 1.0.89 downloads a 5 MB binary `/v1/bundle/archive` through the proxy; matched
    # with its invalid bytes as they were, it raised and lost every session's usage.
    test "collect_usage reads the responses around a binary body" do
      stub_request(:get, GrokAdapter::MODELS_URL).to_return(status: 401, body: "")
      archive = { direction: "response", host: "cli-chat-proxy.grok.com", path: "/v1/bundle/archive", status_code: 200,
                  body_encoding: "base64", body: Base64.strict_encode64("PK\x03\x04\xFF\xFE\x00usage".b) }.to_json

      @adapter.collect_usage(@session, { "logs/http.log" => "#{archive}\n#{mitm_line(chat_completion_body)}\n" })

      assert_equal 600, @session.reload.usage_statistic.input_tokens
    end

    # Measured on 1.0.89: every `/v1/responses` answer carries its cost, and a signed-in
    # account cannot read the price sheet at all.
    test "collect_usage takes the cost xAI reports for each response" do
      body = { model: "grok-4.7", usage: { input_tokens: 15_480, input_tokens_details: { cached_tokens: 1_664 },
                                           output_tokens: 600, output_tokens_details: { reasoning_tokens: 582 },
                                           cost_in_usd_ticks: 320_640_000 } }.to_json

      @adapter.collect_usage(@session, { "logs/http.log" => "#{mitm_line(body, host: 'cli-chat-proxy.grok.com', path: '/v1/responses')}\n" })

      stat = @session.reload.usage_statistic
      assert_equal [ 13_816, 1_664, 600 ], [ stat.input_tokens, stat.cache_read_tokens, stat.output_tokens ]
      assert_equal BigDecimal("3.2064"), stat.total_cents_precise
      assert_not_requested :get, GrokAdapter::MODELS_URL
    end

    # == Subscription usage ==

    test "fetch_subscription_usage returns nil for an API-key login" do
      assert_nil @adapter.fetch_subscription_usage(@adapter.extract_credentials(api_key_auth_json))
    end

    test "fetch_subscription_usage maps the weekly credit window and monthly spend as extra usage" do
      Grok::Api.expects(:billing).with(access_token: "grok-session-token", user_id: nil).returns({
        "config" => {
          "creditUsagePercent" => 42.0,
          "currentPeriod" => { "type" => "USAGE_PERIOD_TYPE_WEEKLY", "end" => "2026-08-21T12:00:00Z" },
          "monthlyLimit" => { "val" => "100" },
          "used" => { "val" => "40" }
        }
      })

      usage = @adapter.fetch_subscription_usage(@adapter.extract_credentials(oauth_auth_json))

      assert_equal "ok", usage[:status]
      assert_equal %w[grok_weekly], usage[:windows].pluck(:key)

      weekly = usage[:windows].first
      assert_in_delta 42.0, weekly[:utilization]
      assert_equal "2026-08-21T12:00:00Z", weekly[:resets_at]
      assert_equal 10_080, weekly[:window_duration_mins]

      extra = usage[:extra_usage]
      assert extra[:enabled]
      assert_in_delta 40.0, extra[:utilization]
      assert_in_delta 100.0, extra[:monthly_limit]
      assert_in_delta 40.0, extra[:used_credits]
    end

    test "fetch_subscription_usage reports ok with no windows when the billing view reports neither" do
      Grok::Api.expects(:billing).with(access_token: "grok-session-token", user_id: nil).returns({
        "config" => { "subscriptionTier" => "supergrok" }
      })

      usage = @adapter.fetch_subscription_usage(@adapter.extract_credentials(oauth_auth_json))

      assert_equal "ok", usage[:status]
      assert_empty usage[:windows]
      assert_nil usage[:extra_usage]
    end

    test "fetch_subscription_usage passes the stored user id to the billing endpoint" do
      credentials = { "auth" => { GrokAdapter::OAUTH_SCOPE => { "key" => "tok", "user_id" => "u-1" } } }
      Grok::Api.expects(:billing).with(access_token: "tok", user_id: "u-1").returns({
        "config" => { "creditUsagePercent" => 10.0, "currentPeriod" => { "end" => "2026-08-21T12:00:00Z" } }
      })

      assert_equal "ok", @adapter.fetch_subscription_usage(credentials)[:status]
    end

    test "fetch_subscription_usage exposes authentication, throttling and transport states" do
      credentials = @adapter.extract_credentials(oauth_auth_json)

      Grok::Api.stubs(:billing).raises(Grok::Api::UnauthorizedError.new("unauthorized", status: 401))
      assert_equal({ status: "unauthorized" }, @adapter.fetch_subscription_usage(credentials))

      Grok::Api.stubs(:billing).raises(Grok::Api::HTTPError.new("slow", status: 429))
      assert_equal({ status: "rate_limited" }, @adapter.fetch_subscription_usage(credentials))

      Grok::Api.stubs(:billing).raises(Grok::Api::TimeoutError, "timeout")
      assert_equal({ status: "unavailable" }, @adapter.fetch_subscription_usage(credentials))
    end

    # == Misc contract ==

    test "default_config_paths surfaces the paths the UI hints at" do
      assert_equal [ "~/.grok/config.toml", "AGENTS.md" ], GrokAdapter.default_config_paths
    end

    test "no extra env fields are required before the auth container starts" do
      assert_equal [], @adapter.required_env_fields
      assert_equal false, @adapter.requires_env_fields? # rubocop:disable Minitest/RefuteFalse
      assert_equal({}, @adapter.env_vars_from_metadata({ "anything" => "here" }))
    end
  end
end
