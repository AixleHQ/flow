# frozen_string_literal: true

require "test_helper"
require "shellwords"
require "open3"

module Agents
  class CursorCliAdapterTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    setup do
      @adapter = CursorCliAdapter.new
    end

    test "config_path returns cursor auth.json path" do
      assert_equal "/home/cursor/.config/cursor/auth.json", @adapter.config_path
    end

    test "home_dir returns cursor home" do
      assert_equal "/home/cursor", @adapter.home_dir
    end

    test "auth_required_keys returns accessToken" do
      assert_equal %w[accessToken], @adapter.auth_required_keys
    end

    test "auth_complete? returns true with accessToken" do
      content = { "accessToken" => "token123" }.to_json
      assert @adapter.auth_complete?(content)
    end

    test "auth_complete? returns false without accessToken" do
      content = { "refreshToken" => "refresh" }.to_json
      refute @adapter.auth_complete?(content)
    end

    test "extract_credentials extracts token fields" do
      content = {
        "accessToken" => "access123",
        "refreshToken" => "refresh456",
        "otherField" => "ignored"
      }.to_json

      credentials = @adapter.extract_credentials(content)

      assert_equal "access123", credentials["accessToken"]
      assert_equal "refresh456", credentials["refreshToken"]
      refute credentials.key?("otherField")
    end

    test "generate_config returns tokens" do
      credentials = { "accessToken" => "access", "refreshToken" => "refresh" }

      config = @adapter.generate_config(credentials)

      assert_equal "access", config["accessToken"]
      assert_equal "refresh", config["refreshToken"]
    end

    test "generate_config handles missing refreshToken" do
      credentials = { "accessToken" => "access" }

      config = @adapter.generate_config(credentials)

      assert_equal "access", config["accessToken"]
      refute config.key?("refreshToken")
    end

    test "config_path_alt returns alternative cursor auth.json path" do
      assert_equal "/home/cursor/.cursor/auth.json", @adapter.config_path_alt
    end

    test "auth_watch_path returns comma-separated paths" do
      assert_equal "/home/cursor/.config/cursor/auth.json,/home/cursor/.cursor/auth.json", @adapter.auth_watch_path
    end

    test "auth_file_paths returns both auth paths" do
      assert_equal [ "/home/cursor/.config/cursor/auth.json", "/home/cursor/.cursor/auth.json" ], @adapter.auth_file_paths
    end

    test "config_files returns auth, cli-config, and workspace-trust files" do
      credentials = { "accessToken" => "access", "refreshToken" => "refresh" }

      files = @adapter.config_files(credentials, { workspace: "/project" })

      # Primary auth file (XDG path)
      assert files.key?("/home/cursor/.config/cursor/auth.json")
      auth = JSON.parse(files["/home/cursor/.config/cursor/auth.json"])
      assert_equal "access", auth["accessToken"]

      # Alternative auth file
      assert files.key?("/home/cursor/.cursor/auth.json")
      auth_alt = JSON.parse(files["/home/cursor/.cursor/auth.json"])
      assert_equal "access", auth_alt["accessToken"]

      # CLI config
      assert files.key?("/home/cursor/.cursor/cli-config.json")
      cli_config = JSON.parse(files["/home/cursor/.cursor/cli-config.json"])
      assert_equal 1, cli_config["version"]
      assert_includes cli_config["permissions"]["allow"], "Shell(git)"
      assert_includes cli_config["permissions"]["deny"], "Shell(sudo)"
      refute_includes cli_config["permissions"]["deny"], "Shell(rm)"
      assert cli_config.dig("network", "useHttp1ForAgent")

      # Workspace trust
      trust_path = "/home/cursor/.cursor/projects/project/.workspace-trusted"
      assert files.key?(trust_path)
      trust = JSON.parse(files[trust_path])
      assert_equal "/project", trust["workspacePath"]
      assert trust["trustedAt"].present?
    end

    test "config_files uses default workspace when not provided" do
      credentials = { "accessToken" => "access" }
      files = @adapter.config_files(credentials)

      trust_path = "/home/cursor/.cursor/projects/workspace/.workspace-trusted"
      assert files.key?(trust_path)
    end

    # No URL in a command: the CLI strips `//` comments from the file before parsing it,
    # and an `http://` in a command string silently drops every hook (measured on 2026.10.22).
    test "config_files installs a user hook per event that forwards it to the session's collector and answers {}" do
      files = @adapter.config_files({ "accessToken" => "access" }, { otel_endpoint: "http://otlp-ingest:4318", full_telemetry: true })
      config = JSON.parse(files["/home/cursor/.cursor/hooks.json"])

      assert_equal 1, config["version"]
      assert_equal %w[sessionStart beforeSubmitPrompt preToolUse postToolUse postToolUseFailure afterAgentThought
                      afterAgentResponse stop subagentStart subagentStop preCompact sessionEnd], config["hooks"].keys
      assert_equal "python3 -I /opt/mitm/otlp_hook.py cursor-agent stop \\{\\} || true", config.dig("hooks", "stop", 0, "command")
      assert_not_includes files["/home/cursor/.cursor/hooks.json"], "//"
    end

    test "config_files installs no hooks without full telemetry" do
      files = @adapter.config_files({ "accessToken" => "access" }, { otel_endpoint: "http://otlp-ingest:4318" })

      assert_not files.key?("/home/cursor/.cursor/hooks.json")
    end

    test "default_env_vars gives the hooks the collector and the session, with full telemetry and a collector" do
      session = build(:terminal_session, agent_type: "cursor_cli", route_token: "tok-123")
      plain_env = @adapter.default_env_vars(session, callbacks: hosted_callbacks)
      session.stubs(:full_telemetry?).returns(true)

      env = @adapter.default_env_vars(session, callbacks: hosted_callbacks)
      runner_env = @adapter.default_env_vars(session, callbacks: hosted_callbacks.merge(otel: nil))

      assert_equal [ Settings.otel.endpoint, UsageStatistics::SessionKey.resource_attributes(session) ],
                   env.values_at("AIXLE_OTLP_ENDPOINT", "AIXLE_OTLP_RESOURCE_ATTRIBUTES")
      assert_empty runner_env.keys.grep(/\AAIXLE_OTLP/)
      assert_empty plain_env.keys.grep(/\AAIXLE_OTLP/)
    end

    test "default_env_vars turns key-bound login off for the login and every session" do
      session = build(:terminal_session, agent_type: "cursor_cli")

      assert_equal "0", @adapter.default_env_vars(session, callbacks: hosted_callbacks)["CURSOR_CLI_DPOP_LOGIN"]
    end

    # A subagent writes its chat beside its parent's, after it, without a meta.json — the
    # layout CLI 2026.12.02 leaves in ~/.cursor/chats.
    test "conversation_id_command names the newest chat the session talks in, never a subagent's" do
      in_cursor_home(chats: { "older" => 100, "newer" => 200 }, subagents: { "subagent" => 300 }) do |home|
        assert_equal "newer", run_in(home, @adapter.conversation_id_command)
      end
    end

    test "conversation_ids_command lists every chat in the container, subagents' included" do
      in_cursor_home(chats: { "older" => 100, "newer" => 200 }, subagents: { "subagent" => 300 }) do |home|
        assert_equal %w[newer older subagent], run_in(home, @adapter.conversation_ids_command).split.sort
      end
    end

    # =========================================================================
    # session_command
    # =========================================================================

    test "session_command runs the pinned CLI without updating it" do
      assert_equal "agent --force --disable-auto-update", @adapter.session_command(mode: "interactive")
      assert_equal "agent --force --disable-auto-update", @adapter.session_command(mode: "non_interactive")
    end

    test "session_command appends a shell-escaped model flag when model provided" do
      assert_equal "agent --force --disable-auto-update --model gpt-5.1",
                   @adapter.session_command(mode: "interactive", model: "gpt-5.1")
      # Space in the model name must be shell-escaped so it stays one argument.
      assert_equal "agent --force --disable-auto-update --model claude\\ sonnet",
                   @adapter.session_command(mode: "interactive", model: "claude sonnet")
    end

    # Task #324: the CLI refuses a partial bracket override such as
    # `composer-2.5[effort=low]` and exits. A session row that still carries a level
    # from before Cursor stopped offering one must launch on its model alone.
    test "session_command passes the model as it is and never attaches a reasoning effort" do
      assert_equal [ "agent", "--force", "--disable-auto-update", "--model", "composer-2.5" ],
                   Shellwords.split(@adapter.session_command(mode: "non_interactive", model: "composer-2.5", effort: "low"))
      assert_equal [ "--model", "claude-opus-5-5[context=300k,effort=low,fast=false]" ],
                   Shellwords.split(@adapter.session_command(mode: "interactive",
                                                             model: "claude-opus-5-5[context=300k,effort=low,fast=false]",
                                                             effort: "high")).last(2)
      assert_equal "agent --force --disable-auto-update", @adapter.session_command(mode: "interactive", effort: "high")
    end

    # =========================================================================
    # mcp_config
    # =========================================================================

    test "mcp_config emits mcp.json + pre-approvals for stdio and remote servers" do
      project = create(:project, :standalone)
      stdio = create(:mcp_server, :stdio_transport,
                     name: "playwright", command: "npx @playwright/mcp --headless",
                     env: { "KEY" => "v" }, scope: project)
      remote = create(:mcp_server, :with_headers,
                      name: "context7", url: "https://mcp.context7.com/v1", scope: project)

      result = @adapter.mcp_config([ stdio, remote ])

      mcp = JSON.parse(result["/workspace/.cursor/mcp.json"])
      servers = mcp["mcpServers"]

      # stdio server: command/args/env, no url. The baked-browser path is injected
      # into every stdio server's env (task #340) and the server's own env is merged
      # on top of it.
      # The line was stored split, so the package spec sits in `args` where the
      # #340 version pin can reach it — it could not when it was part of `command`.
      assert_equal "npx", servers["playwright"]["command"]
      assert_equal [ "@playwright/mcp@#{Agents::BaseAdapter::PLAYWRIGHT_MCP_VERSION}", "--headless" ],
                   servers["playwright"]["args"]
      assert_equal({ "PLAYWRIGHT_BROWSERS_PATH" => "/opt/playwright-browsers", "KEY" => "v" },
                   servers["playwright"]["env"])
      refute servers["playwright"].key?("url")

      # remote (sse) server: url + headers, no command
      assert_equal "https://mcp.context7.com/v1", servers["context7"]["url"]
      assert_equal({ "Authorization" => "Bearer test-token" }, servers["context7"]["headers"])
      refute servers["context7"].key?("command")

      # One pre-approval per server, "<name>-<16 hex>" (Cursor's approval hash).
      approvals = JSON.parse(result["/home/cursor/.cursor/projects/workspace/mcp-approvals.json"])
      assert_equal 2, approvals.size
      assert(approvals.all? { |a| a.match?(/\A(playwright|context7)-[0-9a-f]{16}\z/) },
             "approvals should be name-hash pairs, got #{approvals.inspect}")
    end

    test "mcp_config pins the Playwright MCP command to the baked version (task #340)" do
      project = create(:project, :standalone)
      stdio = create(:mcp_server, :stdio_transport,
                     name: "playwright", command: "npx",
                     args: [ "@playwright/mcp@latest", "--headless" ], scope: project)

      mcp = JSON.parse(@adapter.mcp_config([ stdio ])["/workspace/.cursor/mcp.json"])
      args = mcp["mcpServers"]["playwright"]["args"]

      pinned = "@playwright/mcp@#{Agents::BaseAdapter::PLAYWRIGHT_MCP_VERSION}"
      assert_equal [ pinned, "--headless" ], args
      # Emitted command cannot float independently of PLAYWRIGHT_MCP_VERSION.
      refute_includes args, "@playwright/mcp@latest"
    end

    # =========================================================================
    # fetch_available_models
    # =========================================================================

    test "fetch_available_models parses the Cursor GetUsableModels response" do
      body = {
        "models" => [
          { "modelId" => "claude-4-sonnet", "displayName" => "Claude 4 Sonnet", "description" => "Balanced" },
          { "modelId" => "gpt-5", "displayName" => "GPT-5" },
          { "displayName" => "no id, dropped" }
        ]
      }.to_json
      stub_request(:post, CursorCliAdapter::CURSOR_MODELS_URL)
        .to_return(status: 200, body: body, headers: { "Content-Type" => "application/json" })

      models = @adapter.fetch_available_models({ "accessToken" => "tok-abc" })

      assert_equal 2, models.size
      assert_equal(
        { model_id: "claude-4-sonnet", display_name: "Claude 4 Sonnet", description: "Balanced" },
        models.first
      )
      # display_name falls back to the model id; description defaults to "".
      assert_equal({ model_id: "gpt-5", display_name: "GPT-5", description: "" }, models.last)
    end

    test "fetch_available_models refreshes the token on 401 and persists the new one" do
      user = create(:user, company: create(:company))
      credential = create(:agent_credential, :cursor_cli, user: user,
                          config_data: { "accessToken" => "stale", "refreshToken" => "refresh-1" })

      models_body = { "models" => [ { "modelId" => "auto", "displayName" => "Auto" } ] }.to_json
      stub_request(:post, CursorCliAdapter::CURSOR_MODELS_URL)
        .to_return(status: 401, body: "")
        .to_return(status: 200, body: models_body, headers: { "Content-Type" => "application/json" })
      stub_request(:post, CursorCliAdapter::CURSOR_AUTH_URL)
        .to_return(status: 200,
                   body: { "access_token" => "fresh-token", "id_token" => "id", "shouldLogout" => false }.to_json,
                   headers: { "Content-Type" => "application/json" })

      models = @adapter.fetch_available_models({ "accessToken" => "stale" }, credential: credential)

      assert_equal [ { model_id: "auto", display_name: "Auto", description: "" } ], models
      # Refreshed credentials are persisted for the next session — the same token in both
      # slots, because the endpoint returns no new refresh token.
      credential.reload
      assert_equal "fresh-token", credential.config_data["accessToken"]
      assert_equal "fresh-token", credential.config_data["refreshToken"]
    end

    # The web path used to call the vendor directly and log the outcome at INFO: 40+
    # failed refreshes a day on production, and not one recorded on the credential.
    test "fetch_available_models records a refresh the vendor refuses" do
      user = create(:user, company: create(:company))
      credential = create(:agent_credential, :cursor_cli, user: user,
                          config_data: { "accessToken" => "stale", "refreshToken" => "r1" })
      stub_request(:post, CursorCliAdapter::CURSOR_MODELS_URL).to_return(status: 401, body: "")
      stub_request(:post, CursorCliAdapter::CURSOR_AUTH_URL).to_return(status: 404, body: "<!DOCTYPE html>")

      assert_empty @adapter.fetch_available_models({ "accessToken" => "stale" }, credential: credential)

      assert_equal 1, credential.reload.refresh_failure_count
      assert_match(/404/, credential.refresh_error)
    end

    # =========================================================================
    # collect_usage — the events Cursor billed for the session's chats
    # =========================================================================

    test "collect_usage persists the events of the session's chats as a UsageStatistic" do
      session = cursor_session(conversation_ids: %w[parent subagent])
      stub_cursor_events(
        usage_event("e1", session, conversation: "parent", model: "claude-4-sonnet",
                    tokens: { "inputTokens" => 1000, "outputTokens" => 200, "cacheReadTokens" => 800,
                              "cacheWriteTokens" => 50, "totalCents" => 3.5 }),
        usage_event("e2", session, conversation: "subagent", model: "gpt-5",
                    tokens: { "inputTokens" => 500, "outputTokens" => 100, "totalCents" => 1.5 }),
        usage_event("e3", session, conversation: "a-neighbour", model: "gpt-5",
                    tokens: { "inputTokens" => 999, "totalCents" => 9.9 })
      )

      @adapter.collect_usage(session, {})

      stat = session.reload.usage_statistic
      assert_equal 1500, stat.input_tokens
      assert_equal 300, stat.output_tokens
      assert_equal 800, stat.cache_read_tokens
      assert_equal 50, stat.cache_write_tokens
      assert_equal BigDecimal("5.0"), stat.total_cents_precise
      assert_equal %w[claude-4-sonnet gpt-5], stat.models.sort
      assert_equal %w[e1 e2], stat.events_data.map { |e| e["usageEventId"] }.sort
      assert_equal "cursor_api", stat.source
      assert_equal({ "matched_by" => "conversation", "total_fetched" => 3, "matched" => 2 },
                   session.metadata["usage_api_result"].slice("matched_by", "total_fetched", "matched"))
    end

    test "collect_usage brings the totals of a session that already ended up to date" do
      session = cursor_session(conversation_ids: %w[parent])
      stub_cursor_events(usage_event("e1", session, conversation: "parent", charged: 4.2))

      @adapter.collect_usage(session, {})

      assert_equal 5, session.reload.cost_cents
    end

    test "collect_usage reads again a little later when Cursor has billed nothing yet" do
      session = cursor_session(conversation_ids: %w[parent])
      stub_cursor_events

      assert_enqueued_with(job: Cursor::CollectSessionUsageJob, args: [ session.id ]) do
        @adapter.collect_usage(session, {})
      end
      assert_nil session.reload.usage_statistic

      assert_no_enqueued_jobs(only: Cursor::CollectSessionUsageJob) do
        @adapter.collect_usage(session, {}, retry_if_missing: false)
      end
    end

    test "collect_usage prices an event at what Cursor charged, its token rate included" do
      stat = collect_usage_of(
        { "model" => "claude-sonnet (Auto Balanced)", "isTokenBasedCall" => true,
          "tokenUsage" => { "inputTokens" => 30, "outputTokens" => 900, "cacheReadTokens" => 70_000,
                            "cacheWriteTokens" => 6_000, "totalCents" => 12.5 },
          "cursorTokenFee" => 3.25, "chargedCents" => 15.75 }
      )

      assert_equal BigDecimal("15.75"), stat.total_cents_precise
      assert_equal 16, stat.cost_cents
      assert_equal 70_000, stat.cache_read_tokens
    end

    test "collect_usage prices an event Cursor reported no charge for at its token price" do
      stat = collect_usage_of({ "model" => "gpt-5", "tokenUsage" => { "inputTokens" => 500, "totalCents" => 4.4 } })

      assert_equal BigDecimal("4.4"), stat.total_cents_precise
      assert_equal 5, stat.cost_cents
    end

    test "collect_usage prices an Auto event at its charge when that is below its token price" do
      stat = collect_usage_of(
        { "model" => "default", "tokenUsage" => { "inputTokens" => 500, "totalCents" => 9.0 }, "chargedCents" => 6.0 }
      )

      assert_equal BigDecimal("6.0"), stat.total_cents_precise
      assert_equal 6, stat.cost_cents
    end

    test "collect_usage adds nothing for an event that is not token-based" do
      stat = collect_usage_of(
        { "model" => "gpt-5", "tokenUsage" => { "inputTokens" => 500, "totalCents" => 1.5 }, "chargedCents" => 1.5 },
        { "model" => "gpt-5", "isTokenBasedCall" => false, "chargedCents" => 0 }
      )

      assert_equal BigDecimal("1.5"), stat.total_cents_precise
      assert_equal 2, stat.cost_cents
      assert_equal 2, stat.events_count
    end

    # =========================================================================
    # fetch_subscription_usage — dashboard plan windows
    # =========================================================================

    test "fetch_subscription_usage returns nil when there is no access token" do
      assert_nil @adapter.fetch_subscription_usage({ "refreshToken" => "refresh" })
    end

    test "fetch_subscription_usage maps the plan, model pools and on-demand as extra usage" do
      Cursor::Api.expects(:usage_summary).with(access_token: "tok").returns({
        "billingCycleStart" => "2024-07-31T06:40:00.000Z",
        "billingCycleEnd" => "2024-08-30T06:40:00.000Z",
        "membershipType" => "pro",
        "isUnlimited" => false,
        "individualUsage" => {
          "plan" => { "enabled" => true, "totalPercentUsed" => 42.0, "autoPercentUsed" => 30.0, "apiPercentUsed" => 12.0 },
          "onDemand" => { "enabled" => true, "used" => 5, "limit" => 10, "totalPercentUsed" => 50.0 }
        }
      })

      usage = @adapter.fetch_subscription_usage({ "accessToken" => "tok" })

      assert_equal "ok", usage[:status]
      assert_equal %w[cursor_plan cursor_models cursor_other_models], usage[:windows].pluck(:key)

      plan = usage[:windows].find { |w| w[:key] == "cursor_plan" }
      assert_in_delta 42.0, plan[:utilization]
      assert_equal "2024-08-30T06:40:00Z", plan[:resets_at]
      assert_equal 43_200, plan[:window_duration_mins]

      extra = usage[:extra_usage]
      assert extra[:enabled]
      assert_in_delta 50.0, extra[:utilization]
      assert_in_delta 10.0, extra[:monthly_limit]
      assert_in_delta 5.0, extra[:used_credits]
    end

    test "fetch_subscription_usage prefers the overall pool when the plan pool is disabled" do
      Cursor::Api.expects(:usage_summary).with(access_token: "tok").returns({
        "billingCycleStart" => "2024-07-31T06:40:00.000Z",
        "billingCycleEnd" => "2024-08-30T06:40:00.000Z",
        "individualUsage" => {
          "plan" => { "enabled" => false, "totalPercentUsed" => 99.0 },
          "overall" => { "enabled" => true, "totalPercentUsed" => 10.0, "autoPercentUsed" => 5.0, "apiPercentUsed" => 5.0 }
        }
      })

      usage = @adapter.fetch_subscription_usage({ "accessToken" => "tok" })

      plan = usage[:windows].find { |w| w[:key] == "cursor_plan" }
      assert_in_delta 10.0, plan[:utilization]
    end

    test "fetch_subscription_usage omits disabled on-demand and absent pools" do
      Cursor::Api.expects(:usage_summary).with(access_token: "tok").returns({
        "billingCycleStart" => "2024-07-31T06:40:00.000Z",
        "billingCycleEnd" => "2024-08-30T06:40:00.000Z",
        "individualUsage" => {
          "plan" => { "enabled" => true, "totalPercentUsed" => 12.0 },
          "onDemand" => { "enabled" => false, "totalPercentUsed" => 88.0 }
        }
      })

      usage = @adapter.fetch_subscription_usage({ "accessToken" => "tok" })

      assert_equal %w[cursor_plan], usage[:windows].pluck(:key)
      assert_nil usage[:extra_usage]
    end

    test "fetch_subscription_usage shows only the total for a team-seat account with no split percentages" do
      Cursor::Api.expects(:usage_summary).with(access_token: "tok").returns({
        "billingCycleStart" => "2024-07-31T06:40:00.000Z",
        "billingCycleEnd" => "2024-08-30T06:40:00.000Z",
        "individualUsage" => {
          "overall" => { "enabled" => true, "used" => 40, "limit" => 100, "remaining" => 60 }
        }
      })

      usage = @adapter.fetch_subscription_usage({ "accessToken" => "tok" })

      assert_equal %w[cursor_plan], usage[:windows].pluck(:key)
      assert_in_delta 40.0, usage[:windows].first[:utilization]
      assert_nil usage[:extra_usage]
    end

    test "fetch_subscription_usage still maps epoch cycle bounds from older endpoints" do
      Cursor::Api.expects(:usage_summary).with(access_token: "tok").returns({
        "billingCycleStart" => 1_722_408_000,
        "billingCycleEnd" => 1_725_000_000,
        "individualUsage" => { "plan" => { "enabled" => true, "totalPercentUsed" => 20.0 } }
      })

      usage = @adapter.fetch_subscription_usage({ "accessToken" => "tok" })

      plan = usage[:windows].find { |w| w[:key] == "cursor_plan" }
      assert_equal "2024-08-30T06:40:00Z", plan[:resets_at]
      assert_equal 43_200, plan[:window_duration_mins]
    end

    test "fetch_subscription_usage exposes authentication, throttling and transport states" do
      credentials = { "accessToken" => "tok" }

      Cursor::Api.stubs(:usage_summary).raises(Cursor::Api::UnauthorizedError.new("unauthorized", status: 401))
      assert_equal({ status: "unauthorized" }, @adapter.fetch_subscription_usage(credentials))

      Cursor::Api.stubs(:usage_summary).raises(Cursor::Api::HTTPError.new("slow", status: 429))
      assert_equal({ status: "rate_limited" }, @adapter.fetch_subscription_usage(credentials))

      Cursor::Api.stubs(:usage_summary).raises(Cursor::Api::TimeoutError, "timeout")
      assert_equal({ status: "unavailable" }, @adapter.fetch_subscription_usage(credentials))
    end

    # =========================================================================
    # refresh! — the contract read off the desktop IDE and confirmed live
    # =========================================================================
    #
    # The endpoint is the one the IDE itself refreshes against: JSON to
    # api2.cursor.sh/oauth/token with its client id. It answers `access_token` and
    # `id_token` and NO refresh token, plus `shouldLogout` when the login is over.

    test "refresh! posts the IDE's request shape" do
      user = create(:user, company: create(:company))
      credential = create(:agent_credential, :cursor_cli, user: user,
                          config_data: { "accessToken" => "old", "refreshToken" => "r1" })
      request = stub_request(:post, CursorCliAdapter::CURSOR_AUTH_URL)
        .with(headers: { "Content-Type" => "application/json" },
              body: { grant_type: "refresh_token",
                      client_id: CursorCliAdapter::CURSOR_CLIENT_ID,
                      refresh_token: "r1" }.to_json)
        .to_return(status: 200,
                   body: { access_token: "new", id_token: "id", shouldLogout: false }.to_json,
                   headers: { "Content-Type" => "application/json" })

      assert_equal({ status: :refreshed, detail: nil }, @adapter.refresh!(credential))
      assert_requested(request)
    end

    # No new refresh token comes back, and the one from login carries its own 60-day
    # expiry — so keeping it would let the credential die on schedule however often we
    # refreshed. The IDE writes the new access token into both slots; so do we.
    test "refresh! writes the new token into both slots so the window rolls forward" do
      user = create(:user, company: create(:company))
      credential = create(:agent_credential, :cursor_cli, user: user,
                          config_data: { "accessToken" => "old", "refreshToken" => "r1" })
      stub_request(:post, CursorCliAdapter::CURSOR_AUTH_URL)
        .to_return(status: 200,
                   body: { access_token: "new", id_token: "id", shouldLogout: false }.to_json,
                   headers: { "Content-Type" => "application/json" })

      @adapter.refresh!(credential)

      credential.reload
      assert_equal "new", credential.config_data["accessToken"]
      assert_equal "new", credential.config_data["refreshToken"]
    end

    # 200 with shouldLogout is the server ending the session, not a transient failure:
    # retrying it three times before condemning the row only delays the sign-in.
    test "refresh! treats shouldLogout as permanent" do
      user = create(:user, company: create(:company))
      credential = create(:agent_credential, :cursor_cli, user: user,
                          config_data: { "accessToken" => "old", "refreshToken" => "r1" })
      stub_request(:post, CursorCliAdapter::CURSOR_AUTH_URL)
        .to_return(status: 200, body: { shouldLogout: true, error: "policy" }.to_json,
                   headers: { "Content-Type" => "application/json" })

      result = @adapter.refresh!(credential)

      assert_equal :error, result[:status]
      assert result[:permanent]
      assert_equal "old", credential.reload.config_data["accessToken"]
    end

    test "refresh! treats a rejected grant as permanent and a server error as transient" do
      user = create(:user, company: create(:company))
      credential = create(:agent_credential, :cursor_cli, user: user,
                          config_data: { "accessToken" => "old", "refreshToken" => "r1" })

      stub_request(:post, CursorCliAdapter::CURSOR_AUTH_URL).to_return(status: 401, body: "")
      rejected = @adapter.refresh!(credential)
      assert_equal :error, rejected[:status]
      assert rejected[:permanent]

      stub_request(:post, CursorCliAdapter::CURSOR_AUTH_URL).to_return(status: 500, body: "boom")
      transient = @adapter.refresh!(credential)
      assert_equal :error, transient[:status]
      assert_equal false, transient[:permanent] # rubocop:disable Minitest/RefuteFalse
    end

    test "refresh! returns error when no refresh token is present" do
      user = create(:user, company: create(:company))
      credential = create(:agent_credential, :cursor_cli, user: user,
                          config_data: { "accessToken" => "old" })

      assert_equal :error, @adapter.refresh!(credential)[:status]
    end

    test "fetch_available_models does not retry with a logout verdict" do
      user = create(:user, company: create(:company))
      credential = create(:agent_credential, :cursor_cli, user: user,
                          config_data: { "accessToken" => "stale", "refreshToken" => "r1" })
      stub_request(:post, CursorCliAdapter::CURSOR_MODELS_URL).to_return(status: 401, body: "")
      stub_request(:post, CursorCliAdapter::CURSOR_AUTH_URL)
        .to_return(status: 200, body: { shouldLogout: true }.to_json,
                   headers: { "Content-Type" => "application/json" })

      assert_empty @adapter.fetch_available_models({ "accessToken" => "stale" }, credential: credential)
    end

    test "token_expires_at decodes the JWT exp (ms) from the accessToken" do
      exp = 2.hours.from_now.to_i
      assert_equal exp * 1000, @adapter.token_expires_at({ "accessToken" => jwt_with_exp(exp) })
    end

    test "token_expires_at returns nil when the accessToken is opaque or missing" do
      assert_nil @adapter.token_expires_at({ "accessToken" => "opaque" })
      assert_nil @adapter.token_expires_at({})
    end

    test "the chat Cursor keeps in SQLite is exported for the session page, and collected under a name that says whose it is" do
      adapter = CursorCliAdapter.new

      assert_equal "python3 /opt/aixle/cursor-chat --home /home/cursor", adapter.chat_export_command
      assert_includes adapter.session_log_paths, "/home/cursor/.aixle/cursor-chat/*.jsonl"
      name = adapter.session_log_name("/home/cursor/.aixle/cursor-chat/0b1c2d3e.jsonl")
      assert_equal "0b1c2d3e.cursor-chat.jsonl", name
      assert Sessions::Chat::CursorTranscript.stored?(name)
      assert_equal "http.log", adapter.session_log_name("/var/log/mitm/http.log")
    end

    private

    def collect_usage_of(*events)
      session = cursor_session(conversation_ids: %w[chat])
      stub_cursor_events(*events.each_with_index.map do |e, i|
        e.merge("usageEventId" => "e#{i}", "conversationId" => "chat", "owningUser" => "500",
                "timestamp" => ((session.started_at + 1.minute + i).to_f * 1000).to_i.to_s)
      end)

      @adapter.collect_usage(session, {})
      session.reload.usage_statistic
    end

    def cursor_session(conversation_ids:)
      user = create(:user, company: create(:company))
      create(:agent_credential, :cursor_cli, user: user, config_data: { "accessToken" => "session-token" })
      create(:terminal_session, :collected, agent_type: "cursor_cli", user: user,
                                            metadata: { "conversation_ids" => conversation_ids })
    end

    def stub_cursor_events(*events)
      stub_request(:post, "#{Cursor::Api::DASHBOARD_SERVICE_URL}/GetMe")
        .to_return(status: 200, body: { userId: 500 }.to_json)
      stub_request(:post, "#{Cursor::Api::DASHBOARD_SERVICE_URL}/GetFilteredUsageEvents")
        .to_return(status: 200, body: { usageEventsDisplay: events, totalUsageEventsCount: events.size }.to_json)
    end

    def usage_event(id, session, conversation:, model: "composer-2.5", charged: nil, tokens: { "totalCents" => 1.0 })
      { "usageEventId" => id, "conversationId" => conversation, "owningUser" => "500", "model" => model,
        "timestamp" => ((session.started_at + 1.minute).to_f * 1000).to_i.to_s, "tokenUsage" => tokens,
        "chargedCents" => charged }.compact
    end

    # Chat directories as ~/.cursor/chats/<workspace hash>/<id>/ with the given mtimes; a
    # main chat has a meta.json, a subagent's has none.
    def in_cursor_home(chats:, subagents:)
      Dir.mktmpdir do |home|
        workspace = File.join(home, ".cursor/chats/0123abcd")
        chats.merge(subagents).each do |id, mtime|
          dir = File.join(workspace, id)
          FileUtils.mkdir_p(dir)
          if chats.key?(id)
            File.write(File.join(dir, "meta.json"), "{}")
            File.utime(mtime, mtime, File.join(dir, "meta.json"))
          end
          File.write(File.join(dir, "store.db"), "")
          File.utime(mtime, mtime, dir)
        end
        yield home
      end
    end

    def run_in(home, command)
      output, status = Open3.capture2("sh", "-c", "cd #{Shellwords.shellescape(home)} && #{command}")
      assert status.success?, "#{command} failed"
      output.strip
    end

    # Minimal unsigned JWT carrying an `exp` claim (seconds).
    def jwt_with_exp(exp_seconds)
      header = Base64.urlsafe_encode64({ alg: "none" }.to_json, padding: false)
      payload = Base64.urlsafe_encode64({ exp: exp_seconds }.to_json, padding: false)
      "#{header}.#{payload}.sig"
    end
  end
end
