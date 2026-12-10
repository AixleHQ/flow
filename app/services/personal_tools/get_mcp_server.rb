# frozen_string_literal: true

module PersonalTools
  # `list_mcp_servers` answers "what is wired up here" in five fields. This
  # answers "should I trust and use this one": where it points, what it was
  # installed from, whether its tool declarations moved after approval, and
  # whether the caller still has to sign in.
  class GetMCPServer < Base
    tool do
      display_name "Get MCP Server"
      description "Return one configured MCP server in full: transport and endpoint, connector provenance " \
                  "and version, tool-baseline drift, and auth state. Header and env VALUES are never " \
                  "returned — only which keys exist."
      audience :user
      tags :resources
      read_only
      returns "ToolOutputs::MCPServerResource"
      param :project_id, type: :integer, description: "Project id.", required: true
      param :mcp_server_id, type: :integer, description: "MCP server id (see list_mcp_servers).", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::MCPServersPolicy, project: project)

      server = MCPServer.visible_for_project(project).find_by(id: params[:mcp_server_id])
      return error("MCP server not found in this project") unless server

      catalog = Connector.find_by(name: server.connector_name) if server.from_connector?
      success(ToolOutputs::MCPServerResource.new(server, params: { catalog: catalog }).to_h)
    end
  end
end
