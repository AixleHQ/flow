# frozen_string_literal: true

require "test_helper"

# Policy (Api::V1::Projects::MCPServers::ToolCatalogsPolicy): show => project_accessible?,
# create => project_writable?.
class Api::V1::Projects::MCPServers::ToolCatalogsAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @server = create(:mcp_server, :custom, :stdio_transport, scope: @project, name: "local", command: "npx",
                                                               args: [ "-y", "local-mcp-server@0.1.2" ])
  end

  teardown { teardown_authz }

  test "show is a project read" do
    assert_project_read(transport: :api) { get api_v1_project_mcp_server_tool_catalog_path(@project, @server), as: :json }
  end

  test "create is a project write" do
    assert_project_write(transport: :api, allowed: :unprocessable_entity) do
      post api_v1_project_mcp_server_tool_catalog_path(@project, @server), as: :json
    end
  end
end
