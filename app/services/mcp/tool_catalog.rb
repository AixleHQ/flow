# frozen_string_literal: true

module MCP
  # The tool names, with descriptions, that the tool limit picker offers for a server
  # (docs/design/mcp-step-tool-allowlist.md §4.1).
  #
  # An OAuth server's list is read only when a member asks for it, with a credential
  # that member can use: never in the background (epic INV-7). A server Flow reaches
  # with its own headers, or with none, is read the same way, on request.
  module ToolCatalog
    Result = Struct.new(:status, :error, keyword_init: true) do
      def ok? = status == :ok
    end

    module_function

    # Reads the server's tool list now and keeps it.
    # @return [Result] status :ok, :unsupported, :needs_connection, :unauthorized or :error
    def fetch!(server, user:)
      return Result.new(status: :unsupported, error: "#{server.name} runs inside the agent container, so Flow cannot list its tools") if server.transport_stdio?

      token = server.oauth? ? Oauth::TokenService.access_token_for(server: server, user: user) : nil
      probe = ToolListProbe.new(server: server, access_token: token).catalog
      return Result.new(status: probe.status, error: probe.error) unless probe.ok?

      server.update_columns(tool_catalog: probe.tools, tool_catalog_at: Time.current)
      Result.new(status: :ok)
    rescue Oauth::ReauthRequired
      Result.new(status: :needs_connection, error: "Connect #{server.name} first: Flow reads its tool list with your connection")
    end

    # What the picker offers: the last list a person fetched, or else the names of the
    # snapshot taken when the server was installed, without descriptions.
    # @return [Hash] tools: [{name:, description:}], source: "catalog" | "snapshot" | "none", fetched_at:
    def for_picker(server)
      if server.tool_catalog.present?
        { tools: server.tool_catalog.map { |tool| { name: tool["name"].to_s, description: tool["description"].presence } },
          source: "catalog", fetched_at: server.tool_catalog_at }
      elsif (names = Array(server.tool_snapshot["tools"]).filter_map { |tool| tool["name"].presence }).any?
        { tools: names.sort.map { |name| { name: name, description: nil } }, source: "snapshot", fetched_at: server.tool_snapshot_at }
      else
        { tools: [], source: "none", fetched_at: nil }
      end
    end
  end
end
