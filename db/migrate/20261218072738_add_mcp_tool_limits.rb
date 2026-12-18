# frozen_string_literal: true

# Tool limits on MCP server links (docs/design/mcp-step-tool-allowlist.md). On a
# link, NULL means no limit. A session keeps the limits it started with, by server id.
# A server's tool catalog is the list, with descriptions, that a person fetched for
# the limit picker.
class AddMCPToolLimits < ActiveRecord::Migration[8.1]
  def change
    add_column :step_resource_links, :mcp_allowed_tools, :jsonb
    add_column :workflow_resource_links, :mcp_allowed_tools, :jsonb
    add_column :terminal_sessions, :mcp_tool_limits, :jsonb, default: {}, null: false
    add_column :mcp_servers, :tool_catalog, :jsonb, default: [], null: false
    add_column :mcp_servers, :tool_catalog_at, :datetime
  end
end
