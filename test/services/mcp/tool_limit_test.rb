# frozen_string_literal: true

require "test_helper"

class MCP::ToolLimitTest < ActiveSupport::TestCase
  test "a limit is a list of exact names, blanks and repeats dropped" do
    assert_nil MCP::ToolLimit.normalize(nil)
    assert_equal %w[search_issues get_issue], MCP::ToolLimit.normalize([ " search_issues ", "", "get_issue", "search_issues" ])
    assert_equal [], MCP::ToolLimit.normalize([])

    assert_raises(MCP::ToolLimit::Invalid) { MCP::ToolLimit.normalize("search_issues") }
    assert_raises(MCP::ToolLimit::Invalid) { MCP::ToolLimit.normalize([ 42 ]) }
    assert_raises(MCP::ToolLimit::Invalid) { MCP::ToolLimit.normalize([ "a" * 129 ]) }
    assert_raises(MCP::ToolLimit::Invalid) { MCP::ToolLimit.normalize_map({ "tracker" => [ "a" ] }) }
  end

  test "routes narrow: a tool must be allowed by every route that carries a limit" do
    assert_nil MCP::ToolLimit.intersect(nil, nil)
    assert_equal %w[a b], MCP::ToolLimit.intersect(nil, %w[a b])
    assert_equal %w[b], MCP::ToolLimit.intersect(%w[a b], %w[b c])
    assert_equal [], MCP::ToolLimit.intersect(%w[a], %w[b])

    limits = MCP::ToolLimit.combine([ 1, 2, 3 ], { 1 => %w[a b], 2 => %w[x] }, { 1 => %w[b c], 4 => %w[z] })

    assert_equal({ "1" => %w[b], "2" => %w[x] }, limits)
  end

  test "a session's limit allows its tools, no entry allows every tool, and one it cannot read allows none" do
    server = build_stubbed(:mcp_server, id: 7)
    session = TerminalSession.new

    session.mcp_tool_limits = { 7 => %w[search_issues] }
    assert_equal %w[search_issues], MCP::ToolLimit.for(session, server)

    session.mcp_tool_limits = {}
    assert_nil MCP::ToolLimit.for(session, server)

    session[:mcp_tool_limits] = { "7" => "search_issues" }
    assert_equal [], MCP::ToolLimit.for(session, server)
  end

  test "a session refuses limits it cannot read" do
    session = TerminalSession.new(mcp_tool_limits: { "7" => "search_issues" })

    session.validate

    assert_includes session.errors[:mcp_tool_limits], "a tool limit is a list of tool names"
  end
end
