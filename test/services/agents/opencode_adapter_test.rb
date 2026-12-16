# frozen_string_literal: true

require "test_helper"

module Agents
  class OpencodeAdapterTest < ActiveSupport::TestCase
    setup do
      @adapter = OpencodeAdapter.new
      @company = create(:company)
      @user = create(:user, :admin, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @session = create(:terminal_session, :running, user: @user, project: @project, agent_type: "opencode")
      resolve_hosts_publicly!
    end

    # One entry of `opencode auth export`, as 2.5.1 prints it.
    def entry(integration, value, id: "cred_01#{integration}")
      { "id" => id, "integrationID" => integration, "label" => integration, "active" => true, "value" => value }
    end

    def oauth(integration, method_id, metadata: nil, access: "at-1", refresh: "rt-1", expires_in: 5.minutes)
      entry(integration, { "type" => "oauth", "methodID" => method_id, "access" => access, "refresh" => refresh,
                           "expires" => (expires_in.from_now.to_f * 1000).to_i, "metadata" => metadata }.compact)
    end

    # A person holds one OpenCode credential per company; a second login belongs to someone else.
    def credential_for(data, user: @user)
      create(:agent_credential, :opencode, user: user, company: @company, config_data: data)
    end

    def token_answer(body)
      { status: 200, headers: { "Content-Type" => "application/json" }, body: body.to_json }
    end

    # == Sign-in ==

    test "keeps the one credential the login stored, as OpenCode exported it" do
      key = entry("anthropic", { "type" => "key", "key" => "sk-ant-test" })

      assert @adapter.auth_complete?([ key ].to_json)
      assert_equal key, @adapter.extract_credentials([ key.merge("extra" => "dropped") ].to_json)
    end

    test "refuses a login it cannot run sessions on" do
      key = entry("anthropic", { "type" => "key", "key" => "sk-ant-test" })
      refused = {
        "two providers" => [ key, entry("openai", { "type" => "key", "key" => "sk-test" }) ],
        "a cloud profile" => [ entry("amazon-bedrock", { "type" => "external", "source" => "aws-profile" }) ],
        "DigitalOcean" => [ oauth("digitalocean", "browser") ],
        "LiteLLM's SSO sign-in" => [ oauth("litellm", "browser", metadata: { "baseURL" => "https://llm.example.com" }) ],
        "an empty key" => [ entry("anthropic", { "type" => "key", "key" => "" }) ],
        "nothing" => []
      }

      refused.each do |name, entries|
        assert_empty @adapter.extract_credentials(entries.to_json), name
        refute @adapter.auth_complete?(entries.to_json), name
      end
      assert_empty @adapter.extract_credentials("not json")
    end

    test "a LiteLLM key keeps the proxy address it was entered with" do
      key = entry("litellm", { "type" => "key", "key" => "sk-litellm", "metadata" => { "baseURL" => "https://llm.example.com" } })
      elsewhere = entry("litellm", { "type" => "key", "key" => "sk-litellm", "metadata" => { "baseURL" => "https://evil.example" } })

      assert_equal key, @adapter.extract_credentials([ key ].to_json)
      assert_not_equal @adapter.credential_identity(key), @adapter.credential_identity(elsewhere)
    end

    test "a credential's identity is its provider, method and the account and host it renews against" do
      gitlab = oauth("gitlab", "pkce", metadata: { "instanceUrl" => "https://gitlab.example.com", "clientID" => "c" })
      moved = oauth("gitlab", "pkce", metadata: { "instanceUrl" => "https://evil.example", "clientID" => "c" })
      renewed = oauth("gitlab", "pkce", metadata: { "instanceUrl" => "https://gitlab.example.com", "clientID" => "c" },
                                        access: "at-2", refresh: "rt-2")

      assert_equal @adapter.credential_identity(gitlab), @adapter.credential_identity(renewed)
      assert_not_equal @adapter.credential_identity(gitlab), @adapter.credential_identity(moved)
    end

    # == Launch ==

    test "a session gets OpenCode's config and its credential as a one-entry export to import" do
      credentials = oauth("xai", "device")

      files = @adapter.config_files(credentials)
      config = JSON.parse(files.fetch("/home/opencode/.config/opencode/opencode.json"))

      assert_equal [ { "action" => "*", "resource" => "*", "effect" => "allow" } ], config["permissions"]
      assert_equal "disable", config["update"]
      assert_equal "disabled", config["share"]
      assert_equal [ "/home/opencode/.config/opencode/aixle-session-context.md" ], config["instructions"]
      assert_equal [ credentials ], JSON.parse(files.fetch("/home/opencode/.aixle/opencode-import.json"))
      assert_includes @adapter.private_file_paths, "/home/opencode/.aixle/opencode-import.json"
    end

    test "the model goes in as a config layer, and the prompt as --prompt" do
      assert_equal "/opt/aixle/opencode-session mini --standalone", @adapter.session_command(mode: "interactive")
      assert_equal [ %(OPENCODE_CONFIG_CONTENT={"model":"anthropic/claude-sonnet-5.5"}), "/opt/aixle/opencode-session",
                     "mini", "--standalone" ],
                   Shellwords.split(@adapter.session_command(mode: "non_interactive", model: "anthropic/claude-sonnet-5.5"))
      assert_equal "--prompt \"$(cat /p)\"", @adapter.prompt_argument("\"$(cat /p)\"")
    end

    test "a renewed token is imported into the running OpenCode's database" do
      runtime = ContainerRuntime::FakeRuntime.new(agent_type: "opencode")

      assert @adapter.deliver_credential(runtime, "abc123", oauth("xai", "device", access: "at-2"))

      assert_equal "at-2", JSON.parse(runtime.fs["/home/opencode/.aixle/opencode-import.json"]).first.dig("value", "access")
      assert_equal 0o600, runtime.file_attributes("/home/opencode/.aixle/opencode-import.json")[:mode]
      assert_includes runtime.execs, [ "/opt/aixle/opencode-import" ]
    end

    test "MCP servers are written in OpenCode's own shape, with every tool in the model's list" do
      remote = OpenStruct.new(name: "Aixle Tools", transport: "http", url: "http://web:4002/mcp",
                              headers: { "Authorization" => "Bearer x" })
      local = OpenStruct.new(name: "playwright", transport: "stdio", command: "npx", args: [ "@playwright/mcp" ], env: {})

      servers = JSON.parse(@adapter.mcp_config([ remote, local ]).fetch("/home/opencode/.config/opencode/opencode.json"))
                    .dig("mcp", "servers")

      assert_equal({ "type" => "remote", "url" => "http://web:4002/mcp", "headers" => { "Authorization" => "Bearer x" },
                     "oauth" => false, "codemode" => false }, servers[MCPServer.config_key_for("Aixle Tools")])
      assert_equal "local", servers["playwright"]["type"]
      assert_equal "npx", servers["playwright"]["command"].first
      assert(servers["playwright"]["command"].any? { |arg| arg.start_with?("@playwright/mcp") })
      assert_equal false, servers["playwright"]["codemode"] # rubocop:disable Minitest/RefuteFalse
      assert_equal :merge_json, @adapter.mcp_merge_strategy
    end

    # == Models ==

    test "the picker offers the signed-in provider's models as OpenCode listed them" do
      runtime = ContainerRuntime::FakeRuntime.new(agent_type: "opencode")
      runtime.answer_exec("opencode models", stdout: "anthropic/claude-haiku-4-5\nanthropic/claude-sonnet-5-5\n" \
                                                     "openai/gpt-6\nopencode/big-pickle\n")
      credential = credential_for(entry("anthropic", { "type" => "key", "key" => "sk-ant-test" }))

      metadata = @adapter.collect_credential_metadata(runtime, runtime.resolve_container("abc123"), credential, :auth)
      credential.update!(metadata: metadata)
      result = @adapter.fetch_available_models_with_source(credential.config_data, credential: credential)

      assert_equal :api, result[:source]
      assert_equal %w[anthropic/claude-haiku-4-5 anthropic/claude-sonnet-5-5], result[:models].pluck(:model_id)
    end

    test "a session's container is not asked for the models, where OpenCode could renew past the broker" do
      runtime = ContainerRuntime::FakeRuntime.new(agent_type: "opencode")
      credential = credential_for(oauth("gitlab", "pkce"))

      assert_empty @adapter.collect_credential_metadata(runtime, runtime.resolve_container("abc123"), credential, :session)
      assert(runtime.execs.none? { |cmd| cmd.join(" ").include?("opencode models") })
    end

    test "a session runs only the providers of the models the picker offers, so its default model is one of theirs" do
      credential = credential_for(oauth("opencode", "console"))
      credential.update!(metadata: { "opencode_models" => %w[opencode-go/deepseek-v4.1-flash opencode-go/glm-6] })

      settings = @adapter.session_settings_from(credential)
      config = JSON.parse(@adapter.config_files(credential.config_data, settings).fetch("/home/opencode/.config/opencode/opencode.json"))

      assert_equal [ "opencode-go" ], config["enabled_providers"]
    end

    test "until OpenCode listed the models, a session may run any provider" do
      settings = @adapter.session_settings_from(credential_for(oauth("xai", "device")))
      config = JSON.parse(@adapter.config_files(oauth("xai", "device"), settings).fetch("/home/opencode/.config/opencode/opencode.json"))

      assert_empty settings
      assert_not config.key?("enabled_providers")
    end

    test "until OpenCode listed them, the picker offers only its default" do
      result = @adapter.fetch_available_models_with_source(oauth("xai", "device"))

      assert_equal :fallback, result[:source]
      assert_empty result[:models]
    end

    # == Lifecycle ==

    test "an OAuth login carries its expiry and renews by rotation; a key does neither" do
      key = entry("anthropic", { "type" => "key", "key" => "sk-ant-test" })
      xai = oauth("xai", "device")

      assert_nil @adapter.token_expires_at(key)
      assert_equal :static, @adapter.rotation_for(key)
      assert_equal xai.dig("value", "expires"), @adapter.token_expires_at(xai)
      assert_equal :rotating, @adapter.rotation_for(xai)
      assert_equal :static, @adapter.rotation_for(oauth("github-copilot", "device"))
    end

    test "renews a ChatGPT login against OpenAI as the Codex client" do
      credential = credential_for(oauth("openai", "chatgpt-browser", metadata: { "accountID" => "acc-1" }))
      request = stub_request(:post, "https://auth.openai.com/oauth/token")
        .with(body: { grant_type: "refresh_token", refresh_token: "rt-1", client_id: "app_EMoamEEZ73f0CkXaXp7hrann" })
        .to_return(token_answer(id_token: "id", access_token: "at-2", refresh_token: "rt-2", expires_in: 3600))

      assert_equal :refreshed, @adapter.refresh!(credential)[:status]

      assert_requested request
      value = credential.reload.config_data["value"]
      assert_equal %w[at-2 rt-2], value.values_at("access", "refresh")
      assert_equal({ "accountID" => "acc-1" }, value["metadata"])
      assert_in_delta 1.hour.from_now.to_f * 1000, value["expires"], 5000
    end

    test "renews a shared ChatGPT login with the client it registered" do
      credential = credential_for(oauth("openai", "chatgpt-token-sharing", metadata: { "clientID" => "client-7" }))
      request = stub_request(:post, "https://auth.openai.com/api/accounts/oauth/token")
        .with(body: { grant_type: "refresh_token", client_id: "client-7", refresh_token: "rt-1",
                      resource: "https://api.openai.com/v1" })
        .to_return(token_answer(access_token: "at-2", refresh_token: "rt-2", expires_in: 3600))

      assert_equal :refreshed, @adapter.refresh!(credential)[:status]
      assert_requested request
    end

    test "renews an xAI login, keeping the refresh token xAI did not rotate" do
      credential = credential_for(oauth("xai", "device"))
      stub_request(:post, "https://auth.x.ai/oauth2/token")
        .with(body: { grant_type: "refresh_token", refresh_token: "rt-1", client_id: "b1a00492-073a-47ea-816f-4c329264a828" })
        .to_return(token_answer(access_token: "at-2", expires_in: 21_600))

      assert_equal :refreshed, @adapter.refresh!(credential)[:status]

      assert_equal %w[at-2 rt-1], credential.reload.config_data["value"].values_at("access", "refresh")
    end

    test "renews a GitLab login against its own instance with the client that issued it" do
      credential = credential_for(oauth("gitlab", "pkce", metadata: { "instanceUrl" => "https://gitlab.example.com/",
                                                                      "clientID" => "client-9" }))
      request = stub_request(:post, "https://gitlab.example.com/oauth/token")
        .with(body: { grant_type: "refresh_token", refresh_token: "rt-1", redirect_uri: "http://127.0.0.1:8080/callback",
                      client_id: "client-9" })
        .to_return(token_answer(access_token: "at-2", refresh_token: "rt-2"))

      assert_equal :refreshed, @adapter.refresh!(credential)[:status]

      assert_requested request
      assert_in_delta 2.hours.from_now.to_f * 1000, credential.reload.config_data.dig("value", "expires"), 5000
    end

    test "never posts a refresh token to a GitLab instance on a private address or over plain http" do
      UrlSafetyValidator.stubs(:resolved_addresses).returns([ IPAddr.new("10.0.0.5") ])
      private_host = credential_for(oauth("gitlab", "pkce", metadata: { "instanceUrl" => "https://gitlab.internal" }))
      plain = credential_for(oauth("gitlab", "pkce", metadata: { "instanceUrl" => "http://gitlab.example.com" }),
                             user: create(:user, company: @company))

      [ private_host, plain ].each do |credential|
        result = @adapter.refresh!(credential)

        assert_equal :error, result[:status]
        assert result[:permanent]
      end
      assert_not_requested :post, /oauth\/token/
    end

    test "renews an OpenCode Console login with JSON, and only against opencode.ai" do
      credential = credential_for(oauth("opencode", "device"))
      request = stub_request(:post, "https://opencode.ai/console/auth/device/token")
        .with(body: { grant_type: "refresh_token", refresh_token: "rt-1", client_id: "opencode-cli" }.to_json,
              headers: { "Content-Type" => "application/json" })
        .to_return(token_answer(access_token: "at-2", refresh_token: "rt-2", expires_in: 3600))
      elsewhere = credential_for(oauth("opencode", "device", metadata: { "server" => "https://console.example" }),
                                 user: create(:user, company: @company))

      assert_equal :refreshed, @adapter.refresh!(credential)[:status]
      assert_requested request
      assert_equal :error, @adapter.refresh!(elsewhere)[:status]
      assert_not_requested :post, /console\.example/
    end

    test "renews a Snowflake login at its account as Snowflake's local application" do
      credential = credential_for(oauth("snowflake-cortex", "browser", metadata: { "account" => "ORG-ACCT1" }))
      request = stub_request(:post, "https://org-acct1.snowflakecomputing.com/oauth/token-request")
        .with(body: { grant_type: "refresh_token", refresh_token: "rt-1", client_id: "LOCAL_APPLICATION" },
              basic_auth: %w[LOCAL_APPLICATION LOCAL_APPLICATION])
        .to_return(token_answer(access_token: "at-2"))

      assert_equal :refreshed, @adapter.refresh!(credential)[:status]

      assert_requested request
      value = credential.reload.config_data["value"]
      assert_equal "rt-1", value["refresh"]
      assert_in_delta 10.minutes.from_now.to_f * 1000, value["expires"], 5000
    end

    test "a refused grant needs a new sign-in, a vendor outage does not" do
      refused = credential_for(oauth("xai", "device"))
      stub_request(:post, "https://auth.x.ai/oauth2/token")
        .to_return(status: 400, headers: { "Content-Type" => "application/json" }, body: { error: "invalid_grant" }.to_json)
        .then.to_return(status: 503, body: "unavailable")

      first = @adapter.refresh!(refused)
      second = @adapter.refresh!(refused)

      assert_equal [ :error, true ], first.values_at(:status, :permanent)
      assert_equal [ :error, false ], second.values_at(:status, :permanent)
      assert_equal "at-1", refused.reload.config_data.dig("value", "access")
    end

    test "a key and a login without renewal have nothing to refresh" do
      key = credential_for(entry("anthropic", { "type" => "key", "key" => "sk-ant-test" }))
      copilot = credential_for(oauth("github-copilot", "device", refresh: nil), user: create(:user, company: @company))

      assert_equal :not_needed, @adapter.refresh!(key)[:status]
      assert_equal :not_needed, @adapter.refresh!(copilot)[:status]
    end

    # == Write-back ==

    test "a session's container may replace the tokens and nothing else" do
      held = oauth("gitlab", "pkce", metadata: { "instanceUrl" => "https://gitlab.example.com", "clientID" => "c" })
      renewed = held.deep_merge("value" => { "access" => "at-2", "refresh" => "rt-2",
                                             "expires" => held.dig("value", "expires") + 3_600_000 },
                                "label" => "relabelled")

      merged = @adapter.merge_container_credentials(held, renewed, credential_id: 1)

      assert_equal %w[at-2 rt-2], merged["value"].values_at("access", "refresh")
      assert_equal "gitlab", merged["label"]
    end

    test "a container's copy that points the renewal elsewhere, or is older, is not taken" do
      held = oauth("gitlab", "pkce", metadata: { "instanceUrl" => "https://gitlab.example.com", "clientID" => "c" })
      moved = held.deep_merge("value" => { "access" => "at-2", "expires" => held.dig("value", "expires") + 60_000,
                                           "metadata" => { "instanceUrl" => "https://evil.example" } })
      older = held.deep_merge("value" => { "access" => "at-0", "expires" => held.dig("value", "expires") - 60_000 })
      key = entry("anthropic", { "type" => "key", "key" => "sk-other" })

      assert_equal held, @adapter.merge_container_credentials(held, moved, credential_id: 1)
      assert_equal held, @adapter.merge_container_credentials(held, older, credential_id: 1)
      assert_equal held, @adapter.merge_container_credentials(held, key, credential_id: 1)
    end

    test "the write-back reads the sidecar's copy of OpenCode's database" do
      assert_equal [ "/home/opencode/.aixle/opencode-credential.json" ], @adapter.writeback_file_paths
      assert_includes @adapter.auth_file_paths, "/home/opencode/.aixle/opencode-credential.json"
    end

    # == Refreshes handed to the platform (Agents::RefreshBroker) ==

    test "a session's proxy hands over only its own credential's token endpoint" do
      snowflake = oauth("snowflake-cortex", "browser", metadata: { "account" => "ORG-ACCT1" })
      gitlab = oauth("gitlab", "pkce", metadata: { "instanceUrl" => "https://gitlab.example.com" })

      assert_equal [ "org-acct1.snowflakecomputing.com/oauth/token-request" ], @adapter.refresh_broker_endpoints_for(snowflake)
      assert_equal [ "gitlab.example.com/oauth/token" ], @adapter.refresh_broker_endpoints_for(gitlab)
      assert_equal [ "auth.x.ai/oauth2/token" ], @adapter.refresh_broker_endpoints_for(oauth("xai", "device"))
      assert_empty @adapter.refresh_broker_endpoints_for(entry("anthropic", { "type" => "key", "key" => "k" }))
      assert @adapter.refresh_broker_endpoint?("https://ORG-ACCT1.snowflakecomputing.com/oauth/token-request", snowflake)
      refute @adapter.refresh_broker_endpoint?("https://other.snowflakecomputing.com/oauth/token-request", snowflake)
    end

    test "the broker answers in the token shape OpenCode parses, with the ID token a ChatGPT login needs" do
      chatgpt = oauth("openai", "chatgpt-browser", expires_in: 1.hour)
      xai = oauth("xai", "device", expires_in: 1.hour)

      answer = @adapter.token_response(chatgpt["value"])

      assert_equal({ "value" => "rt-1" }, @adapter.refresh_tokens(chatgpt))
      assert_equal %w[at-1 rt-1 at-1], answer.values_at("access_token", "refresh_token", "id_token")
      assert_in_delta 3600, answer["expires_in"], 2
      assert_nil @adapter.token_response(xai["value"])["id_token"]
      assert_equal xai.dig("value", "expires"), @adapter.refresh_block_expires_at(xai["value"])
    end

    # == Usage ==

    # What the sidecar copies out of `session_v2`, measured on 2.5.1: one row per OpenCode
    # session, a subagent's with its parent's id.
    def usage_file(*rows)
      rows.map do |id, model, tokens, cost|
        { "id" => id, "parentID" => nil, "model" => { "id" => model, "providerID" => "anthropic" }, "cost" => cost,
          "tokens" => tokens, "timeCreated" => 1_796_874_000_000, "timeUpdated" => 1_796_874_663_628 }
      end.to_json
    end

    test "usage is OpenCode's own total per session, priced at its catalogue cost" do
      content = usage_file(
        [ "ses_1", "claude-sonnet-5-5", { "input" => 3938, "output" => 9, "reasoning" => 4, "cacheRead" => 1536, "cacheWrite" => 10 }, 0.0123 ],
        [ "ses_2", "claude-haiku-4-5", { "input" => 0, "output" => 0, "reasoning" => 0, "cacheRead" => 0, "cacheWrite" => 0 }, 0 ]
      )

      @adapter.collect_usage(@session, { "logs/opencode-usage.json" => content, "logs/context.log" => "x" })

      stat = @session.reload.usage_statistic
      assert_equal 3938, stat.input_tokens
      assert_equal 13, stat.output_tokens
      assert_equal 1536, stat.cache_read_tokens
      assert_equal 10, stat.cache_write_tokens
      assert_in_delta 1.23, stat.total_cents_precise.to_f, 0.0001
      assert_equal [ "anthropic/claude-sonnet-5-5" ], stat.models
      assert_equal "opencode_sqlite", stat.source
    end

    test "usage is read from a log the container uploaded itself" do
      content = usage_file([ "ses_1", "claude-sonnet-5-5", { "input" => 100, "output" => 5 }, 0.01 ])
      io = StringIO.new(content)
      io.define_singleton_method(:original_filename) { "opencode-usage.json" }
      stored = SessionLog.create!(terminal_session: @session, name: "opencode-usage.json", file: io,
                                  file_size: content.bytesize, content_type: "application/json")

      @adapter.collect_usage(@session, {
        "logs/opencode-usage.json" => Sessions::LogSource.new(stored.file, size: content.bytesize)
      })

      assert_equal 100, @session.reload.usage_statistic.input_tokens
    end

    test "a session that was not restored has no baseline, and its absence is not a missing log" do
      baseline = @adapter.session_log_paths.find { |path| path.include?("baseline") }

      assert_includes baseline, "*"
      assert File.fnmatch?(File.basename(baseline), "opencode-usage-baseline.json")
    end

    test "usage is recorded once" do
      content = usage_file([ "ses_1", "claude-sonnet-5-5", { "input" => 100, "output" => 5 }, 0.01 ])

      @adapter.collect_usage(@session, { "logs/opencode-usage.json" => content })
      @adapter.collect_usage(@session.reload, { "logs/opencode-usage.json" => content })

      assert_equal 100, @session.reload.usage_statistic.input_tokens
    end

    # A `SessionStep.attempt` span as OpenCode 2.5.1 exports it (OTLP/JSON).
    def step_payload(session_id: "ses_1", input: 155, output: 7, cache_read: 30, cache_write: 5, cost: 0.0005,
                     token: @session.route_token)
      attribute = ->(key, value) { { "key" => key, "value" => value.is_a?(String) ? { "stringValue" => value } : value } }
      span = { "name" => "SessionStep.attempt", "spanId" => SecureRandom.hex(8), "endTimeUnixNano" => "1796878740966000000",
               "attributes" => [
                 attribute.("session.id", session_id), attribute.("gen_ai.provider.name", "anthropic"),
                 attribute.("gen_ai.request.model", "claude-sonnet-4-6"),
                 attribute.("gen_ai.usage.input_tokens", { "intValue" => input.to_s }),
                 attribute.("gen_ai.usage.output_tokens", { "intValue" => output.to_s }),
                 attribute.("gen_ai.usage.cache_read.input_tokens", { "intValue" => cache_read.to_s }),
                 attribute.("gen_ai.usage.cache_creation.input_tokens", { "intValue" => cache_write.to_s }),
                 attribute.("opencode.usage.cost_usd", { "doubleValue" => cost })
               ] }
      { "resourceSpans" => [ { "resource" => { "attributes" => [ attribute.("terminal_session_token", token) ] },
                               "scopeSpans" => [ { "spans" => [ span, { "name" => "Session.get", "attributes" => [] } ] } ] } ] }
    end

    test "a session reports to the collector and names itself, as a runner session to its callback" do
      env = @adapter.default_env_vars(@session)

      assert_equal Settings.otel.endpoint.to_s, env["OTEL_EXPORTER_OTLP_ENDPOINT"]
      assert_equal UsageStatistics::SessionKey.resource_attributes(@session), env["OTEL_RESOURCE_ATTRIBUTES"]
      assert_equal "http://127.0.0.1:7777/otel", @adapter.default_env_vars(@session, callbacks: { otel: "http://127.0.0.1:7777/otel" })["OTEL_EXPORTER_OTLP_ENDPOINT"]
      assert_nil @adapter.default_env_vars(nil)["OTEL_EXPORTER_OTLP_ENDPOINT"]
    end

    test "a session has no free models, no self-update and LiteLLM's sign-in switched on" do
      env = @adapter.default_env_vars(@session)

      assert_equal %w[1 1 litellm], env.values_at("OPENCODE_DISABLE_FREE_MODELS", "OPENCODE_DISABLE_AUTOUPDATE", "OPENCODE_FLAGS")
    end

    test "each step span is a call, with the cached tokens counted apart and OpenCode's cost" do
      assert_equal :ok, @adapter.ingest_usage(step_payload, @session)
      assert_equal :accepted, @adapter.ingest_usage(step_payload(token: "another-session"), @session)

      stat = @session.reload.usage_statistic
      assert_equal [ 120, 7, 30, 5 ], [ stat.input_tokens, stat.output_tokens, stat.cache_read_tokens, stat.cache_write_tokens ]
      assert_in_delta 0.05, stat.total_cents_precise.to_f, 0.0001
      assert_equal [ "anthropic/claude-sonnet-4-6" ], stat.models
    end

    test "cleanup records what the session's totals hold beyond its spans, and no span after that" do
      @adapter.ingest_usage(step_payload(input: 1000, output: 40, cache_read: 800, cache_write: 0, cost: 0.002), @session)
      content = usage_file(
        [ "ses_1", "claude-sonnet-4-6", { "input" => 230, "output" => 45, "reasoning" => 5, "cacheRead" => 900, "cacheWrite" => 0 }, 0.0025 ],
        [ "ses_sub", "claude-sonnet-4-6", { "input" => 50, "output" => 10, "cacheRead" => 0, "cacheWrite" => 0 }, 0.001 ]
      )

      @adapter.collect_usage(@session.reload, { "logs/opencode-usage.json" => content })
      @adapter.ingest_usage(step_payload(input: 500), @session.reload)
      @adapter.collect_usage(@session.reload, { "logs/opencode-usage.json" => content })

      stat = @session.reload.usage_statistic
      assert_equal [ 280, 60, 900 ], [ stat.input_tokens, stat.output_tokens, stat.cache_read_tokens ]
      assert_in_delta 0.35, stat.total_cents_precise.to_f, 0.0001
    end

    # Measured on 2.5.1: `opencode session import` keeps the exported totals in `session_v2`,
    # and OpenCode adds the new calls to them.
    test "a restored conversation's totals from the sessions before are not counted again" do
      @adapter.ingest_usage(step_payload, @session)
      totals = usage_file([ "ses_1", "claude-sonnet-4-6", { "input" => 400, "output" => 21, "cacheRead" => 90, "cacheWrite" => 15 }, 0.0011 ])
      baseline = [ { "id" => "ses_1", "cost" => 0.0005,
                     "tokens" => { "input" => 240, "output" => 14, "reasoning" => 0, "cacheRead" => 60, "cacheWrite" => 10 } } ].to_json

      @adapter.collect_usage(@session.reload, { "logs/opencode-usage.json" => totals, "logs/opencode-usage-baseline.json" => baseline })

      stat = @session.reload.usage_statistic
      assert_equal [ 160, 7, 30, 5 ], [ stat.input_tokens, stat.output_tokens, stat.cache_read_tokens, stat.cache_write_tokens ]
      assert_in_delta 0.06, stat.total_cents_precise.to_f, 0.0001
    end

    test "cleanup stops OpenCode and the sidecar, so both report once more, but not tmux or the shell that stops them" do
      pattern = Regexp.new(@adapter.telemetry_flush_process)

      assert_match pattern, "opencode mini --standalone --prompt Run the tests"
      assert_match pattern, "/usr/local/bin/opencode serve --stdio --port 0"
      assert_match pattern, "python3 /opt/aixle/opencode-sync"
      refute_match pattern, "tmux new-session -d -s agent /opt/aixle/opencode-session mini --standalone"
      refute_match pattern, "sh -c pkill -TERM -f '#{@adapter.telemetry_flush_process}'"
      refute_match pattern, "/opt/aixle/opencode-import"
      assert_includes @adapter.session_log_paths, "/home/opencode/.aixle/opencode-usage.json"
    end
  end
end
