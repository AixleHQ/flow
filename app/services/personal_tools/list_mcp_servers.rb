# frozen_string_literal: true

module PersonalTools
  class ListMCPServers < Base
    tool do
      display_name "List MCP Servers"
      description "List the MCP servers configured in a project."
      audience :user
      tags :resources
      read_only
      returns project_id: :integer, mcp_servers: [ "ToolOutputs::MCPServerRowResource" ]
      param :project_id, type: :integer, description: "Project id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::MCPServersPolicy, project: project)

      servers = MCPServer.visible_for_project(project).limit(100)
      success(project_id: project.id, mcp_servers: ToolOutputs::MCPServerRowResource.new(servers).to_h)
    end
  end
end
