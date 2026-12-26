# frozen_string_literal: true

module Api
  module V1
    module Projects
      module MCPServers
        # The tool names the tool limit picker offers for a server, and a member's
        # request to read them now with a credential they can use
        # (docs/design/mcp-step-tool-allowlist.md §4.1).
        class ToolCatalogsController < Projects::ApplicationController
          REFUSAL_CODES = {
            unsupported: "tool_list_unsupported",
            needs_connection: "tool_list_needs_connection",
            unauthorized: "tool_list_unauthorized",
            error: "tool_list_failed"
          }.freeze

          def show
            render json: catalog_json(current_server)
          end

          def create
            server = current_server
            result = MCP::ToolCatalog.fetch!(server, user: current_user)
            return render json: catalog_json(server.reload) if result.ok?

            render_json_error(:unprocessable_content, REFUSAL_CODES.fetch(result.status), result.error)
          end

          private

          def current_server
            @current_server ||= MCPServer.visible_for_project(current_project).unarchived.find(params[:mcp_server_id])
          end

          def catalog_json(server)
            catalog = MCP::ToolCatalog.for_picker(server)
            { tools: catalog[:tools], source: catalog[:source], fetchedAt: catalog[:fetched_at],
              limitable: MCP::ToolLimit.limitable?(server), transport: server.transport.to_s,
              oauth: server.oauth?, credentialScope: server.credential_scope.to_s }
          end
        end
      end
    end
  end
end
