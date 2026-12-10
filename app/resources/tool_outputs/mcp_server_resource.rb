# frozen_string_literal: true

module ToolOutputs
  # get_mcp_server: where a server points, what it was installed from, whether its tool
  # declarations moved after approval, and whether the caller still has to sign in. Takes the
  # catalog entry a connector install came from in params[:catalog].
  class MCPServerResource < BaseResource
    FROM_CONNECTOR = proc { |server| server.from_connector? }

    typelize_from MCPServer

    attributes :id, :name, :kind, :enabled, :transport, :url

    typelize "string | null"
    attribute(:command) { |server| server.command_line.presence }

    attributes :description, :current_version_number

    attribute(:auth_type) { |server| server.auth_type.to_s }

    attribute(:credential_scope) { |server| server.credential_scope.to_s }

    # Keys only: a value can be a bearer token or an API key.
    typelize "string[]"
    attribute(:header_names) { |server| (server.headers || {}).keys }

    typelize "string[]"
    attribute(:env_names) { |server| (server.env || {}).keys }

    typelize :boolean
    attribute(:from_connector, &:from_connector?)

    attributes :connector_name, :connector_version, if: FROM_CONNECTOR

    # An unpinned package install can resolve a different release at any session start: the
    # one shape a rug pull can move under us.
    typelize :boolean
    attribute(:connector_version_pinned, if: FROM_CONNECTOR, &:connector_version_pinned?)

    # "deleted" means the registry pulled the entry (possible spam or malware). The install
    # keeps working, so the warning has to travel with the read.
    typelize "string | null"
    attribute(:catalog_status, if: FROM_CONNECTOR) { params[:catalog]&.status&.to_s }

    typelize "string | null"
    attribute(:catalog_version, if: FROM_CONNECTOR) { params[:catalog]&.version }

    typelize :boolean
    attribute(:update_available, if: FROM_CONNECTOR) do |server|
      catalog = params[:catalog]
      next false if catalog.nil? || catalog.version.blank? || server.connector_version.blank?

      catalog.version != server.connector_version
    end

    # stdio servers are never probed (that would mean running their package here), so a
    # missing baseline is "not checked", never "verified clean".
    typelize :boolean
    attribute(:tool_baseline_recorded, &:tool_baseline?)

    typelize "Record<string, unknown> | null"
    attribute(:tool_drift) { |server| server.tool_drift.presence }
  end
end
