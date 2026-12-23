# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    module Internal
      module MCPProxy
        # POST /api/v1/internal/mcp_proxy/authorizations (docs/design/mcp-step-tool-allowlist.md §4.2).
        class AuthorizationsControllerTest < ActionDispatch::IntegrationTest
          TOKEN = "mcp-proxy-internal-token-of-32-chars"

          setup do
            Settings.mcp.stubs(:proxy_internal_token).returns(TOKEN)
            @user = create(:user, :with_company)
            @company = @user.companies.first
            @project = create(:project, company: @company, owner: @user)
            @session = create(:terminal_session, :agent_session, :started, user: @user, project: @project, company: @company)
            @server = create(:mcp_server, name: "Tracker", transport: :http, url: "https://mcp.example.com/mcp",
                                          scope: @project, headers: { "X-Api-Key" => "server-secret" })
            @session.mcp_servers << @server
          end

          test "answers where the server is, its credential and no limit" do
            authorize_call

            assert_response :success
            assert_equal "no-store", response.headers["Cache-Control"]
            assert_equal({ "upstream" => "https://mcp.example.com/mcp", "transport" => "http",
                           "headers" => { "X-Api-Key" => "server-secret" }, "limited" => false, "allowed_tools" => nil,
                           "server_name" => "Tracker", "session_id" => @session.id, "server_id" => @server.id },
                         response.parsed_body)
          end

          test "answers the tool limit the session started with" do
            @session.update!(mcp_tool_limits: { @server.id => %w[search_issues] })

            authorize_call

            assert_response :success
            assert response.parsed_body["limited"]
            assert_equal %w[search_issues], response.parsed_body["allowed_tools"]
          end

          test "refuses a limited server that has left http, which a limit needs" do
            @session.update!(mcp_tool_limits: { @server.id => %w[search_issues] })
            @server.update!(transport: :sse)

            authorize_call

            assert_response :forbidden
            assert_equal "Tracker has a tool limit, which needs the http transport, and now uses sse; " \
                         "a person removes the limit or moves the server back to http",
                         response.parsed_body["message"]
          end

          test "an empty limit stays a limit, and a limit that cannot be read allows nothing" do
            @session.update!(mcp_tool_limits: { @server.id => [] })

            authorize_call

            assert response.parsed_body["limited"]
            assert_equal [], response.parsed_body["allowed_tools"]

            @session.update_column(:mcp_tool_limits, { @server.id.to_s => "search_issues" })
            authorize_call

            assert response.parsed_body["limited"]
            assert_equal [], response.parsed_body["allowed_tools"]
          end

          test "refuses a call without the proxy's token, and every call while none is set" do
            post path, params: { session_key: @session.mcp_key, server_id: @server.id }, as: :json
            assert_response :unauthorized

            authorize_call(token: "wrong")
            assert_response :unauthorized

            Settings.mcp.stubs(:proxy_internal_token).returns("")
            authorize_call(token: "")
            assert_response :unauthorized
          end

          test "refuses a key that names no live session" do
            authorize_call(key: "#{@session.id}.forged")
            assert_response :unauthorized
            assert_equal "Unauthorized: valid session key required", response.parsed_body["message"]

            @session.update_columns(state: "terminated")
            authorize_call
            assert_response :unauthorized
          end

          test "refuses the session's key once its owner has left the company" do
            CompanyMembership.where(company: @company, user: @user).update_all(state: "revoked")

            authorize_call

            assert_response :unauthorized
          end

          test "refuses a server the session does not have, a disabled one and a stdio one" do
            other = create(:mcp_server, transport: :http, scope: @project)
            authorize_call(server: other)
            assert_response :not_found

            @server.update!(enabled: false)
            authorize_call
            assert_response :not_found

            stdio = create(:mcp_server, :stdio_transport, command: "npx", args: [ "-y", "some-server@1.0.0" ], scope: @project)
            @session.mcp_servers << stdio
            authorize_call(server: stdio)
            assert_response :not_found
            assert_equal "This session has no such MCP server", response.parsed_body["message"]
          end

          test "a dead OAuth credential asks a person to connect it again" do
            @server.update_columns(auth_type: "oauth", encrypted_headers: nil)
            Oauth::TokenService.stubs(:access_token_for).raises(Oauth::ReauthRequired.new(nil))

            authorize_call

            assert_response :bad_gateway
            assert_match(/connect it again/, response.parsed_body["message"])
          end

          private

          def path = "/api/v1/internal/mcp_proxy/authorizations"

          def authorize_call(token: TOKEN, key: @session.mcp_key, server: @server)
            post path, params: { session_key: key, server_id: server.id.to_s }, as: :json,
                       headers: { "Authorization" => "Bearer #{token}" }
          end
        end
      end
    end
  end
end
