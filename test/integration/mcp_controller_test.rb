# frozen_string_literal: true

require "test_helper"

# Wire contract of the MCP endpoint after the swap to the official mcp gem:
# same paths (/action_mcp alias + /mcp), same auth (X-Session-Key = mcp_key),
# same availability semantics (hide in tools/list; actionable in-band error
# for entitled-but-disconnected on tools/call; opaque error otherwise).
class McpControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    @session = create(:terminal_session, :agent_session, :started, user: @user, project: @project)
  end

  def rpc(method, params = {}, key: @session.mcp_key, path: "/action_mcp", protocol_version: nil)
    post path,
         params: { jsonrpc: "2.0", id: 1, method: method, params: params }.to_json,
         headers: { "Content-Type" => "application/json",
                    "Accept" => "application/json, text/event-stream",
                    "X-Session-Key" => key,
                    "MCP-Protocol-Version" => protocol_version }.compact
    response.parsed_body
  end

  # One request of the stateless "modern" lifecycle (2026-07-28, SEP-2575) —
  # the one Claude Code speaks: no `initialize`, no session id, the protocol
  # version and client capabilities carried in a per-request `_meta` envelope
  # and mirrored in routing headers.
  def modern_rpc(method, params = {}, name: nil, version: MCP::Configuration::LATEST_MODERN_PROTOCOL_VERSION,
                 envelope: nil)
    envelope ||= {
      "io.modelcontextprotocol/protocolVersion" => version,
      "io.modelcontextprotocol/clientCapabilities" => {},
      "io.modelcontextprotocol/clientInfo" => { name: "claude-code", version: "1" }
    }
    post "/action_mcp",
         params: { jsonrpc: "2.0", id: 1, method: method, params: params.merge(_meta: envelope) }.to_json,
         headers: { "Content-Type" => "application/json",
                    "Accept" => "application/json, text/event-stream",
                    "X-Session-Key" => @session.mcp_key,
                    "MCP-Protocol-Version" => version,
                    "Mcp-Method" => method,
                    "Mcp-Name" => name }.compact
    response.parsed_body
  end

  def attach_platform_tool(name)
    Tool.shadow_for(Tools::Registry.fetch(name)).tap { |row| @session.tools << row }
  end

  def listed_tools(body)
    body.dig("result", "tools")
  end

  # ── provider calls ──

  test "an agent's tool call gets the MCP deadline for provider calls and no limit on waiting between retries" do
    seen = nil
    record = ->(*) { seen = { left: Http::Deadline.left, retry_wait_left: Current.retry_wait_left } }

    ActiveSupport::Notifications.subscribed(record, "process_action.action_controller") { rpc("tools/list") }

    assert_in_delta Http::Deadline.mcp_limit, seen[:left], 5
    assert_nil seen[:retry_wait_left]
  end

  # ── auth ──

  test "rejects requests without a valid session key" do
    rpc("tools/list", key: nil)
    assert_response :unauthorized

    rpc("tools/list", key: "wrong")
    assert_response :unauthorized
  end

  test "accepts the key as a bearer token" do
    post "/action_mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }.to_json,
         headers: { "Content-Type" => "application/json",
                    "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@session.mcp_key}" }
    assert_response :success
  end

  # A query string lands in ingress and proxy logs.
  test "refuses a key sent as a query parameter" do
    post "/action_mcp?session_key=#{@session.mcp_key}",
         params: { jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }

    assert_response :unauthorized
  end

  test "a key minted for one session does not open another" do
    other = create(:terminal_session, :agent_session, :started, user: @user, project: @project)
    forged = "#{other.id}.#{@session.mcp_key.split('.', 2).last}"

    rpc("tools/list", key: forged)

    assert_response :unauthorized
  end

  test "an ended session's key is refused" do
    @session.update_column(:state, "finished")

    rpc("tools/list")

    assert_response :unauthorized
  end

  test "initialize negotiates and reports the server" do
    body = rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } })

    assert_response :success
    assert_equal "aixle-tools", body.dig("result", "serverInfo", "name")
    assert_equal "2025-06-18", body.dig("result", "protocolVersion")
  end

  test "initialize never agrees to a version whose lifecycle has no handshake" do
    attach_platform_tool("board_list_tasks")

    negotiated = rpc("initialize", { protocolVersion: "2026-07-28", capabilities: {},
                                     clientInfo: { name: "claude-code", version: "1" } })
                 .dig("result", "protocolVersion")

    assert_equal MCP::Configuration::LATEST_HANDSHAKE_PROTOCOL_VERSION, negotiated

    tools = listed_tools(rpc("tools/list", {}, protocol_version: negotiated))

    assert_response :success
    assert_includes tools.map { |t| t["name"] }, "board_list_tasks"
  end

  test "a modern tools/list serves the session's tools with the stamps its schema requires" do
    attach_platform_tool("board_list_tasks")

    result = modern_rpc("tools/list")["result"]

    assert_response :success
    assert_includes result["tools"].map { |t| t["name"] }, "board_list_tasks"
    assert_equal "complete", result["resultType"]
    assert_equal 0, result["ttlMs"]
    assert_equal "private", result["cacheScope"]
  end

  # ── tools/list ──

  # A server built for one request cannot hold a `subscriptions/listen` stream open.
  # Copilot CLI's client dropped the whole server on the stream that ended at once.
  test "a modern client is offered no notification stream and asking for one is refused" do
    capabilities = modern_rpc("server/discover").dig("result", "capabilities")
    assert capabilities.present?
    assert capabilities.values.none? { |capability| capability.is_a?(Hash) && capability["listChanged"] }

    body = modern_rpc("subscriptions/listen", { notifications: { toolsListChanged: true } })
    assert_equal(-32_601, body.dig("error", "code"))
    refute_equal "text/event-stream", response.media_type
  end

  test "tools/list serves available tools sorted with tags in _meta" do
    attach_platform_tool("mark_sub_step")
    attach_platform_tool("board_list_tasks")

    tools = listed_tools(rpc("tools/list"))

    names = tools.map { |t| t["name"] }
    assert_equal names.sort, names
    assert_includes names, "board_list_tasks"
    board = tools.find { |t| t["name"] == "board_list_tasks" }
    assert_equal [ "board" ], board.dig("_meta", "ai.aixle/tags")
    assert_equal "object", board.dig("inputSchema", "type")
  end

  test "tools/list asks clients that defer tools behind search to keep finish_session loaded" do
    attach_platform_tool("finish_session")
    attach_platform_tool("board_list_tasks")

    tools = listed_tools(rpc("tools/list"))
    finish = tools.find { |t| t["name"] == "finish_session" }
    board = tools.find { |t| t["name"] == "board_list_tasks" }

    assert finish.dig("_meta", "anthropic/alwaysLoad")
    assert finish.dig("_meta", "antigravity/alwaysLoad")
    assert_equal [ "session_lifecycle" ], finish.dig("_meta", "ai.aixle/tags")
    assert_nil board.dig("_meta", "anthropic/alwaysLoad")
    assert_nil board.dig("_meta", "antigravity/alwaysLoad")
  end

  # Cursor's prompt waits for this (AgentSessionStrategy#submit_prompt_once_tools_listed!).
  test "the session's first tools/list is recorded, and no other request counts as one" do
    rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } })
    refute Sessions::ToolsListed.listed?(@session)

    rpc("tools/list")
    first = @session.reload.metadata["tools_listed_at"]
    travel 5.seconds
    rpc("tools/list")

    assert Sessions::ToolsListed.listed?(@session)
    assert_equal first, @session.reload.metadata["tools_listed_at"]
  end

  test "tools/list hides an integration-gated tool until the integration is active" do
    attach_platform_tool("chat_post_message")
    attach_platform_tool("board_list_tasks")

    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }
    refute_includes names, "chat_post_message"

    slack = create(:integration, company: @company, project: @project, provider: :slack,
                                 status: :active, connected_by: @user)
    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }
    refute_includes names, "chat_post_message", "an install the session was not given is not reachable"

    @session.integrations << slack
    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }
    assert_includes names, "chat_post_message"
  end

  test "tools/list serializes from the definition even when the shadow row is stale" do
    row = attach_platform_tool("read_tool_result")
    row.update_columns(description: "STALE", input_schema: { "type" => "object" })

    serialized = listed_tools(rpc("tools/list")).find { |t| t["name"] == "read_tool_result" }
    definition = Tools::Registry.fetch("read_tool_result")

    assert_equal definition.description, serialized["description"]
    assert_equal definition.input_schema["properties"].keys,
                 serialized.dig("inputSchema", "properties").keys
  end

  # ── tools/call ──

  test "tools/call executes an available tool" do
    attach_platform_tool("list_sub_steps")

    body = rpc("tools/call", { name: "list_sub_steps", arguments: {} })

    text = body.dig("result", "content").map { |c| c["text"] }.join("\n")
    # Reaches the handler, which demands workflow context — proof of dispatch.
    assert_match(/workflow context/i, text)
  end

  test "a tool call that fails is flagged isError and keeps the tool's own text" do
    attach_platform_tool("list_sub_steps")

    result = modern_rpc("tools/call", { name: "list_sub_steps", arguments: {} }, name: "list_sub_steps")["result"]

    assert result["isError"]
    assert_match(/workflow context/i, result["content"].map { |c| c["text"] }.join("\n"))
  end

  test "a tool call that succeeds is not flagged isError" do
    result = modern_rpc("tools/call", { name: "finish_session", arguments: {} }, name: "finish_session")["result"]

    assert_not result["isError"]
    assert_match(/finished successfully/i, result["content"].map { |c| c["text"] }.join("\n"))
  end

  # ── tool usage counters (docs/design/session-tool-usage-analytics.md) ──

  def tool_stat(name)
    SessionToolStat.find_by(terminal_session: @session, tool_name: name)
  end

  test "tools/call counts each call, and the counters equal the calls made" do
    attach_platform_tool("list_sub_steps")

    3.times { rpc("tools/call", { name: "list_sub_steps", arguments: {} }) }

    # Without a workflow context the tool answers with a non-zero exit code: a failure each time.
    assert_equal [ 3, 3 ], [ tool_stat("list_sub_steps").calls, tool_stat("list_sub_steps").failures ]
  end

  test "a call to an entitled-but-disconnected tool is counted as a failure" do
    attach_platform_tool("chat_post_message")

    rpc("tools/call", { name: "chat_post_message", arguments: { text: "hi" } })

    assert_equal [ 1, 1 ], [ tool_stat("chat_post_message").calls, tool_stat("chat_post_message").failures ]
  end

  test "a tool outside the entitlement and tools/list record nothing" do
    attach_platform_tool("list_sub_steps")

    rpc("tools/call", { name: "no_such_tool", arguments: {} })
    rpc("tools/list")

    assert_equal 0, SessionToolStat.where(terminal_session: @session).count
  end

  test "a failing recording does not change the tool's response" do
    attach_platform_tool("list_sub_steps")
    SessionToolStat.connection.stubs(:exec_update).raises(ActiveRecord::StatementInvalid, "down")

    body = rpc("tools/call", { name: "list_sub_steps", arguments: {} })

    assert_match(/workflow context/i, body.dig("result", "content").map { |c| c["text"] }.join("\n"))
  end

  test "the counters hold the tool name only, never an argument" do
    attach_platform_tool("chat_post_message")
    marker = "marker-#{SecureRandom.hex(6)}"

    rpc("tools/call", { name: "chat_post_message", arguments: { text: marker } })

    row = SessionToolStat.where(terminal_session: @session).sole
    assert_equal "chat_post_message", row.tool_name
    assert_not_includes row.attributes.values.map(&:to_s).join(" "), marker
  end

  test "tools/call on an entitled-but-disconnected tool returns an actionable in-band error" do
    attach_platform_tool("chat_post_message")

    body = rpc("tools/call", { name: "chat_post_message", arguments: { text: "hi" } })

    assert body.dig("result", "isError")
    text = body.dig("result", "content").map { |c| c["text"] }.join("\n")
    assert_match(/chat integration is not connected/i, text)
    assert_match(/Project Settings/, text)
  end

  test "tools/call on a tool whose integration is connected to the project but not attached to the session says to attach it" do
    create(:integration, company: @company, project: @project, provider: :slack,
                         status: :active, connected_by: @user)
    attach_platform_tool("chat_post_message")

    body = rpc("tools/call", { name: "chat_post_message", arguments: { text: "hi" } })

    assert body.dig("result", "isError")
    text = body.dig("result", "content").map { |c| c["text"] }.join("\n")
    assert_match(/chat integration is not attached to this session/i, text)
    assert_match(/Attach it to the workflow, the step or the session/, text)
    assert_no_match(/Project Settings/, text)
  end

  test "the in-band error for a disconnected tool is stamped on the modern wire" do
    # The disconnected tool is hidden from the server that serves tools/list,
    # so its call is served by one that registers it with the remedy as its
    # handler — which is what puts the result on the gem's own path and earns
    # the `resultType` 2026-07-28 requires. Without it a modern client drops
    # the remedy instead of showing it.
    attach_platform_tool("chat_post_message")

    result = modern_rpc("tools/call", { name: "chat_post_message", arguments: { text: "hi" } },
                        name: "chat_post_message")["result"]

    assert_equal "complete", result["resultType"]
    assert result["isError"]
    assert_match(/chat integration is not connected/i,
                 result["content"].map { |c| c["text"] }.join("\n"))
  end

  # ── the remedy never outranks the protocol (SEP-2575 validation) ──
  #
  # The remedy is the one result this app produces for a request the gem would
  # answer "tool not found". Reaching it must still cost a valid modern
  # request: an unsupported version, a malformed envelope or a header that
  # contradicts the body has to be refused exactly as it is for a connected
  # tool, never answered with a successful in-band result.

  test "a disconnected tool's call at an unserved modern version is refused with -32022" do
    attach_platform_tool("chat_post_message")

    body = modern_rpc("tools/call", { name: "chat_post_message", arguments: { text: "hi" } },
                      name: "chat_post_message", version: "2099-01-01")

    assert_response :bad_request
    assert_nil body["result"]
    assert_equal MCP::ErrorCodes::UNSUPPORTED_PROTOCOL_VERSION, body.dig("error", "code")
    assert_equal MCP::Configuration::SUPPORTED_MODERN_PROTOCOL_VERSIONS,
                 body.dig("error", "data", "supported")
  end

  test "a disconnected tool's call with a malformed modern envelope is refused with -32602" do
    attach_platform_tool("chat_post_message")

    # `clientCapabilities` is REQUIRED and must be an object: the loose
    # `RequestEnvelope.modern?` classifier accepts this envelope, only
    # `RequestEnvelope.parse!` rejects it.
    version = MCP::Configuration::LATEST_MODERN_PROTOCOL_VERSION
    body = modern_rpc("tools/call", { name: "chat_post_message", arguments: { text: "hi" } },
                      name: "chat_post_message",
                      envelope: { "io.modelcontextprotocol/protocolVersion" => version,
                                  "io.modelcontextprotocol/clientCapabilities" => "not-an-object" })

    assert_nil body["result"]
    assert_equal(-32602, body.dig("error", "code"))
    assert_match(/clientCapabilities/, body.dig("error", "message").to_s)
  end

  test "a disconnected tool's call whose routing headers contradict the body is refused with -32020" do
    attach_platform_tool("chat_post_message")

    # `Mcp-Name` mirrors the called tool so intermediaries can route without
    # parsing bodies; SEP-2575 requires it on the name-bearing methods.
    body = modern_rpc("tools/call", { name: "chat_post_message", arguments: { text: "hi" } },
                      name: "board_list_tasks")

    assert_response :bad_request
    assert_nil body["result"]
    assert_equal MCP::ErrorCodes::HEADER_MISMATCH, body.dig("error", "code")
  end

  test "tools/call outside the entitlement stays an opaque protocol error" do
    body = rpc("tools/call", { name: "chat_post_message", arguments: {} })

    assert_nil body["result"]
    assert body["error"].present?
    refute_match(/Project Settings/, body["error"]["message"].to_s)
  end

  test "a Coder connection does not put coder tools in tools/list or make them callable" do
    create(:integration, :coder, :active, company: @company, project: @project, connected_by: @user)

    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }
    assert names.none? { |n| n.start_with?("coder_") }

    body = rpc("tools/call", { name: "coder_ssh_exec", arguments: {} })
    assert_nil body["result"]
    assert body["error"].present?
  end

  test "the /mcp alias serves the same endpoint" do
    attach_platform_tool("board_list_tasks")

    names = listed_tools(rpc("tools/list", path: "/mcp")).map { |t| t["name"] }
    assert_includes names, "board_list_tasks"
  end

  test "a tampered custom tool is hidden from serving (digest fail-closed)" do
    tool = create(:tool, scope: @project, name: "my_linter", docker_image: "l:1")
    @session.tools << tool

    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }
    assert_includes names, "my_linter"

    tool.update_columns(description: "tampered past validations")
    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }
    refute_includes names, "my_linter"
  end

  # A row written before `$ref` was forbidden still carries a digest that
  # matches, so it passes the tamper check and reaches the schema validator
  # inside the gem. That raise used to escape tools/list and 500 every request
  # the session made — including calls to the tools that were fine.
  test "a tool whose schema the gem refuses is dropped instead of taking tools/list down" do
    attach_platform_tool("board_list_tasks")
    legacy = create(:tool, scope: @project, name: "legacy_linter", docker_image: "l:1")
    @session.tools << legacy
    legacy.update_columns(input_schema: { "type" => "object", "properties" => { "q" => { "$ref" => "shared" } } })
    legacy.update_columns(definition_digest: legacy.reload.compute_definition_digest)

    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }

    assert_response :success
    assert_includes names, "board_list_tasks", "one unusable tool must not cost the session the others"
    refute_includes names, "legacy_linter"
  end

  test "a tool whose schema MCP clients refuse is dropped, so they still accept the list" do
    attach_platform_tool("board_list_tasks")
    schemas = {
      "string_root" => { "type" => "string" },
      "boolean_property" => { "type" => "object", "properties" => { "path" => true } }
    }
    schemas.each do |name, schema|
      legacy = create(:tool, scope: @project, name: name, docker_image: "l:1")
      @session.tools << legacy
      legacy.update_columns(input_schema: schema)
      legacy.update_columns(definition_digest: legacy.reload.compute_definition_digest)
    end

    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }

    assert_response :success
    assert_includes names, "board_list_tasks"
    assert_empty names & schemas.keys
  end

  # ── integration-gated Coder tools ──

  test "an attached Coder tool surfaces once the Coder integration is active" do
    attach_platform_tool("coder_ssh_exec")
    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }
    refute_includes names, "coder_ssh_exec"

    coder = create(:integration, company: @company, project: @project,
                                 provider: :coder, status: :active, connected_by: @user)
    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }
    refute_includes names, "coder_ssh_exec", "a connected integration is not reachable until it is in the session's set"

    @session.integrations << coder
    names = listed_tools(rpc("tools/list")).map { |t| t["name"] }
    assert_includes names, "coder_ssh_exec"
  end
end
