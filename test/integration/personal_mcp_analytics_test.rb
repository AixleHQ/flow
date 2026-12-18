# frozen_string_literal: true

require "test_helper"

class PersonalMCPAnalyticsTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :onboarding_completed, company: @company)
    @token = @user.regenerate_mcp_token!
    enable_analytics!
  end

  def rpc(method, params = {})
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: method, params: params }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }
    response.parsed_body["result"]
  end

  def tool_call_events = analytics_events.select { |event| event["event"] == "$mcp_tool_call" }

  test "a tool call is reported with what was called and nothing that was said" do
    rpc("tools/call", name: "list_companies", arguments: {})

    event = tool_call_events.sole
    props = event["properties"]
    assert_equal @user.id.to_s, event["distinct_id"]
    assert_equal "list_companies", props["$mcp_tool_name"]
    assert_equal Tools::PersonalMCP::NAME, props["$mcp_server_name"]
    assert_equal "posthog_mcp_analytics", props["$mcp_source"]
    assert_same false, props["$mcp_is_error"]
    assert_kind_of Numeric, props["$mcp_duration_ms"]
    assert_equal "mcp", props["via"]
    assert_nil props["$mcp_parameters"]
    assert_nil props["$mcp_response"]
  end

  test "a failed call says which tool failed but not the error text" do
    result = rpc("tools/call", name: "list_board_tasks", arguments: { project_id: 0 })
    assert result["isError"]

    props = tool_call_events.sole["properties"]
    assert_same true, props["$mcp_is_error"]
    refute_includes props["$mcp_error_message"].to_s, result["content"].first["text"]
  end

  test "tool schemas keep only their own arguments" do
    tools = rpc("tools/list")["tools"]

    added = tools.flat_map { |tool| tool.dig("inputSchema", "properties")&.keys.to_a } & %w[context llm_model conversation_id]
    assert_empty added
  end

  test "a person in a company with analytics off reports nothing" do
    create(:company_membership, user: @user, company: create(:company, analytics_enabled: false), state: "active")

    rpc("tools/call", name: "list_companies", arguments: {})

    assert_empty analytics_events
  end
end
