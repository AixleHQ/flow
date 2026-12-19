# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    # An interactive session takes tool limits on its MCP servers (docs/design/mcp-step-tool-allowlist.md §4.1).
    class TerminalSessionsToolLimitsTest < ActionDispatch::IntegrationTest
      setup do
        mock_temporal_start
        @company = create(:company)
        @user = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
        create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
        @project = create(:project, company: @company, owner: @user)
        @tracker = create(:mcp_server, :custom, scope: @project, transport: :http, url: "https://tracker.example.com/mcp")
        sign_in_as @user
      end

      test "the session keeps the limits it was started with" do
        start(mcpServerIds: [ @tracker.id ], mcpToolLimits: { @tracker.id.to_s => %w[search_issues] })

        assert_response :success
        assert_equal({ @tracker.id.to_s => %w[search_issues] }, TerminalSession.order(:id).last.mcp_tool_limits)
      end

      test "a limit that is not a list of names refuses the start" do
        start(mcpServerIds: [ @tracker.id ], mcpToolLimits: { @tracker.id.to_s => { "name" => "x" } })

        assert_response :unprocessable_entity
        assert_equal "validation_failed", response.parsed_body["code"]
        assert_match(/tool limit/, response.parsed_body["message"])
      end

      private

      def start(**fields)
        post api_v1_terminal_sessions_path,
             params: { terminal_session: { projectId: @project.id, sessionType: "agent_session", agentType: "claude_code",
                                           mode: "interactive", **fields } }.to_json,
             headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
      end
    end
  end
end
