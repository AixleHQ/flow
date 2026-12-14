# frozen_string_literal: true

require "test_helper"

class LogrageOptionsTest < ActiveSupport::TestCase
  Event = Struct.new(:name, :payload)

  def options_for(path, params = { "files" => { "/home/claude/.claude/.credentials.json" => "{\"refreshToken\":\"rt\"}" } }, **payload)
    Rails.application.config.lograge.custom_options.call(
      Event.new("process_action.action_controller",
                { path: path, params: params, request: ActionDispatch::Request.new(Rack::MockRequest.env_for(path)), **payload })
    )
  end

  test "the MCP and credential endpoints log who called, never their params" do
    %w[/mcp /action_mcp /agents/credentials /agents/credentials/refresh /cloud/aws/credentials /azure/git/credentials].each do |path|
      assert_not options_for(path).key?(:params), "#{path} logged its params"
    end

    logged = options_for("/action_mcp", session: 42)
    assert_equal 42, logged[:session]
  end

  test "an MCP call logs its JSON-RPC method and tool name, and nothing for what it lacks" do
    call = options_for("/action_mcp", session: 42, rpc: "tools/call", tool: "finish_session")
    list = options_for("/action_mcp", session: 42, rpc: "tools/list", tool: nil)
    credentials = options_for("/agents/credentials")

    assert_equal [ "tools/call", "finish_session" ], call.values_at(:rpc, :tool)
    assert_equal({ rpc: "tools/list" }, list.slice(:rpc, :tool))
    assert_empty credentials.slice(:rpc, :tool)
  end

  test "other requests log their (filtered) params and their user" do
    logged = options_for("/company/projects", { "name" => "p" }, user: 7)

    assert_equal({ "name" => "p" }, logged[:params])
    assert_equal 7, logged[:user]
    assert_not logged.key?(:impersonator)
  end

  test "a request made while impersonating names the operator behind it" do
    logged = options_for("/company/projects", {}, user: 7, impersonator: 3)

    assert_equal [ 7, 3 ], logged.values_at(:user, :impersonator)
  end
end
