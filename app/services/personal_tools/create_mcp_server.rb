# frozen_string_literal: true

module PersonalTools
  class CreateMCPServer < Base
    tool do
      display_name "Create MCP Server"
      description "Register a custom MCP server in a project."
      audience :user
      tags :resources
      returns id: :integer, name: :string, kind: enum(*MCPServer.kind.values),
              transport: enum(*MCPServer.transport.values)
      param :project_id, type: :integer, description: "Project id.", required: true
      param :name, type: :string, description: "Server name (shown in the UI; normalized to a lowercase identifier for agents).", required: true
      param :url, type: :string, description: "Server URL (http/sse transports)."
      param :transport, type: :string, description: "Transport.", enum: %w[http sse stdio]
      param :command, type: :string, description: "Command (stdio transport)."
      param :description, type: :string, description: "What the server provides."
    end

    ATTRS = %w[name url transport command description].freeze

    def execute
      project = find_project!
      authorize!(project, :create?, policy: Web::Company::Projects::MCPServersPolicy, project: project)
      attrs = params.slice(*ATTRS).compact
      server = project.mcp_servers.new(attrs.merge(kind: :custom))
      Versions.save!(server, actor: version_actor) { server.save! }
      success(id: server.id, name: server.name, kind: server.kind, transport: server.transport)
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to create MCP server: #{e.message}")
    end
  end
end
