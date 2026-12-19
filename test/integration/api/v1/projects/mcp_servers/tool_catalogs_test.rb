# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    module Projects
      module MCPServers
        # The tool list the tool limit picker offers (docs/design/mcp-step-tool-allowlist.md §4.1).
        class ToolCatalogsTest < ActionDispatch::IntegrationTest
          MCP_URL = "https://tracker.example.com/mcp"

          setup do
            resolve_hosts_publicly!
            @company = create(:company)
            @user = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
            @project = create(:project, company: @company, owner: @user)
            sign_in_as @user
          end

          test "a server nobody has read offers the names it was installed with, without descriptions" do
            server = create(:mcp_server, :custom, scope: @project, transport: :http, url: MCP_URL,
                                                  tool_snapshot: { "tools" => [ { "name" => "update_issue" }, { "name" => "search_issues" } ] })

            get api_v1_project_mcp_server_tool_catalog_path(@project, server), as: :json

            assert_response :success
            assert_equal "snapshot", response.parsed_body["source"]
            assert_equal [ { "name" => "search_issues", "description" => nil }, { "name" => "update_issue", "description" => nil } ],
                         response.parsed_body["tools"]
            assert response.parsed_body["limitable"]
          end

          test "reading the list keeps each tool's name and description" do
            server = create(:mcp_server, :custom, scope: @project, transport: :http, url: MCP_URL)
            stub_tools([ { name: "search_issues", description: "Find issues", inputSchema: { type: "object" } } ])

            post api_v1_project_mcp_server_tool_catalog_path(@project, server), as: :json

            assert_response :success
            assert_equal "catalog", response.parsed_body["source"]
            assert_equal [ { "name" => "search_issues", "description" => "Find issues" } ], response.parsed_body["tools"]
            assert_equal [ { "name" => "search_issues", "description" => "Find issues" } ], server.reload.tool_catalog
          end

          test "an OAuth server nobody connected asks for a connection and reads nothing" do
            server = create(:mcp_server, :custom, scope: @project, transport: :http, url: MCP_URL, auth_type: :oauth,
                                                  credential_scope: :per_user)

            post api_v1_project_mcp_server_tool_catalog_path(@project, server), as: :json

            assert_response :unprocessable_entity
            assert_equal "tool_list_needs_connection", response.parsed_body["code"]
            assert_not_requested :post, MCP_URL
          end

          test "a server that runs in the container cannot be listed or limited" do
            server = create(:mcp_server, :custom, :stdio_transport, scope: @project, name: "local", command: "npx",
                                                               args: [ "-y", "local-mcp-server@0.1.2" ])

            get api_v1_project_mcp_server_tool_catalog_path(@project, server), as: :json
            assert_not response.parsed_body["limitable"]

            post api_v1_project_mcp_server_tool_catalog_path(@project, server), as: :json
            assert_response :unprocessable_entity
            assert_equal "tool_list_unsupported", response.parsed_body["code"]
          end

          private

          def stub_tools(tools)
            stub_request(:post, MCP_URL).to_return do |request|
              rpc = JSON.parse(request.body)
              result = rpc["method"] == "tools/list" ? { tools: tools } : { protocolVersion: "2025-06-18", capabilities: { tools: {} }, serverInfo: { name: "t", version: "1" } }
              { status: 200, body: { jsonrpc: "2.0", id: rpc["id"], result: result }.to_json, headers: { "Content-Type" => "application/json" } }
            end
          end
        end
      end
    end
  end
end
