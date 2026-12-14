# frozen_string_literal: true

require "test_helper"

# Production request logs are how an incident is traced back to an account, and
# MCP calls carry no params in them, so the principal has to be on the line itself.
class RequestLogPrincipalTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :admin, :onboarding_completed, :with_company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @user.companies.first, owner: @user)
    Bullet.enable = false
  end
  teardown { Bullet.enable = true }

  # The fields of the request's log line, built by the app's own lograge config.
  def logged_line
    events = []
    subscriber = ActiveSupport::Notifications.subscribe("process_action.action_controller") { |event| events << event }
    yield
    Rails.application.config.lograge.custom_options.call(events.last)
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  def mcp_call(headers, body = { method: "tools/list" })
    post "/mcp", params: { jsonrpc: "2.0", id: 1, **body }.to_json,
                 headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", **headers }
  end

  test "a signed-in page request is logged with its user" do
    sign_in_as(@user)

    line = logged_line { get company_projects_path }

    assert_equal [ @user.id, nil ], line.values_at(:user, :impersonator)
  end

  test "a request made while impersonating is logged with the person and the operator behind it" do
    operator = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(operator)
    post impersonate_admin_user_path(@user)

    line = logged_line { get company_projects_path }

    assert_equal [ @user.id, operator.id ], line.values_at(:user, :impersonator)
  end

  # The load balancer appends the address it saw to X-Forwarded-For and passes
  # X-Real-IP on as the client wrote it, so only the former names the client.
  test "the logged address is the one the proxies report, never the client's X-Real-IP" do
    line = logged_line do
      get login_path, headers: { "X-Real-IP" => "8.8.8.8",
                                 "X-Forwarded-For" => "8.8.8.8, 198.51.100.7, 10.0.0.5" }
    end

    assert_equal "198.51.100.7", line[:ip]
    assert_equal "8.8.8.8, 198.51.100.7, 10.0.0.5", line[:ff]
  end

  # Rails refuses to choose when Forwarded and X-Forwarded-For disagree, which left
  # the line without an address. Forwarded is not read at all now.
  test "a Forwarded header neither names the logged address nor leaves it out" do
    line = logged_line do
      get login_path, headers: { "Forwarded" => "for=8.8.8.8", "X-Forwarded-For" => "198.51.100.7, 10.0.0.5" }
    end

    assert_equal "198.51.100.7", line[:ip]
  end

  test "a webhook delivery and an MCP call are logged with their host and the client's address" do
    spoofed = { "X-Forwarded-For" => "198.51.100.7, 10.0.0.5", "Forwarded" => "for=8.8.8.8", "Client-IP" => "8.8.4.4" }

    webhook = logged_line { post "/webhooks/gitlab", params: "{}", headers: { "Content-Type" => "application/json", **spoofed } }
    mcp = logged_line { mcp_call(spoofed) }

    assert_equal [ "www.example.com", "198.51.100.7" ], webhook.values_at(:host, :ip)
    assert_equal [ "www.example.com", "198.51.100.7" ], mcp.values_at(:host, :ip)
  end

  # The load balancer appends the address it saw to X-Forwarded-For and passes
  # X-Real-IP on as the client wrote it, so only the former names the client.
  test "the logged address is the one the proxies report, never the client's X-Real-IP" do
    payload = logged_payload do
      get login_path, headers: { "X-Real-IP" => "8.8.8.8",
                                 "X-Forwarded-For" => "8.8.8.8, 198.51.100.7, 10.0.0.5" }
    end

    assert_equal "198.51.100.7", payload[:ip]
    assert_equal "8.8.8.8, 198.51.100.7, 10.0.0.5", payload[:ff]
  end

  # Rails refuses to choose when Forwarded and X-Forwarded-For disagree, which left
  # the line without an address. Forwarded is not read at all now.
  test "a Forwarded header neither names the logged address nor leaves it out" do
    payload = logged_payload do
      get login_path, headers: { "Forwarded" => "for=8.8.8.8", "X-Forwarded-For" => "198.51.100.7, 10.0.0.5" }
    end

    assert_equal "198.51.100.7", payload[:ip]
  end

  test "a request that never looked up a user is logged without one" do
    line = logged_line { get login_path }

    assert_nil line[:user]
  end

  test "a personal MCP call is logged with the token's user, an agent's with its session" do
    token = @user.regenerate_mcp_token!
    session = create(:terminal_session, :agent_session, :started, user: @user, project: @project)

    personal = logged_line { mcp_call("Authorization" => "Bearer #{token}") }
    agent = logged_line { mcp_call("X-Session-Key" => session.mcp_key) }

    assert_equal [ @user.id, nil ], [ personal[:user], personal[:session] ]
    assert_equal [ nil, session.id ], [ agent[:user], agent[:session] ]
  end

  test "an agent's MCP call is logged with its method and the tool it named, and still answered" do
    session = create(:terminal_session, :agent_session, :started, user: @user, project: @project)
    session.tools << Tool.shadow_for(Tools::Registry.fetch("list_sub_steps"))
    key = { "X-Session-Key" => session.mcp_key }

    call = logged_line { mcp_call(key, method: "tools/call", params: { name: "list_sub_steps", arguments: {} }) }
    answer = response.parsed_body
    list = logged_line { mcp_call(key) }
    unknown = logged_line { mcp_call(key, method: "tools/call", params: { name: "no_such_tool" }) }
    forged = logged_line { mcp_call(key, method: "tools/call", params: { name: "x session=1" }) }

    assert_equal [ "tools/call", "list_sub_steps" ], call.values_at(:rpc, :tool)
    assert_match(/workflow context/i, answer.dig("result", "content").pluck("text").join("\n"))
    assert_equal [ "tools/list", nil ], list.values_at(:rpc, :tool)
    assert_equal [ "tools/call", "no_such_tool" ], unknown.values_at(:rpc, :tool)
    assert_equal [ "tools/call", nil ], forged.values_at(:rpc, :tool)
  end

  test "an MCP request whose body is not JSON is answered as before and logs no method" do
    session = create(:terminal_session, :agent_session, :started, user: @user, project: @project)

    line = logged_line do
      post "/mcp", params: "{not json",
                   headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                              "X-Session-Key" => session.mcp_key }
    end

    assert_equal session.id, line[:session]
    assert_nil line[:rpc]
    assert_equal(-32700, response.parsed_body.dig("error", "code"))
  end
end
