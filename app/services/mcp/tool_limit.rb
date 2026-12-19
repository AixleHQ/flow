# frozen_string_literal: true

module MCP
  # Tool limits on MCP servers (docs/design/mcp-step-tool-allowlist.md). A limit is
  # the list of tool names a session may call on one server; nil means no limit.
  #
  # A limit is set on a step's link to a server, on a workflow's base list link, or
  # on an interactive session. A session keeps the limits it started with
  # (`terminal_sessions.mcp_tool_limits`, by server id); the MCP proxy (mcp-proxy/)
  # asks for them on every request through Api::V1::Internal::MCPProxy::AuthorizationsController.
  module ToolLimit
    MAX_TOOLS = 500
    MAX_NAME = 128

    class Invalid < ArgumentError; end

    # The personal MCP's description of a tool limits parameter; `list` names the
    # server list it limits and `reader` the tool that reads it.
    def self.param_doc(list, reader)
      "Tool limits on the MCP servers in #{list}: an object keyed by MCP server id, each value the only tool " \
        "names a session may call on that server, spelled as the server's tools/list names them (not " \
        "mcp__<server>__<tool>). A server left out gets every tool. Only a remote server on the http transport " \
        "takes a limit. Replaces every limit of the list — read the current value with #{reader} first."
    end

    # JSON Schema for one limits object, as the personal MCP takes it.
    LIMITS_SCHEMA = {
      "propertyNames" => { "pattern" => "^[0-9]+$" },
      "additionalProperties" => { "type" => "array", "items" => { "type" => "string", "maxLength" => MAX_NAME },
                                  "maxItems" => MAX_TOOLS }
    }.freeze

    module_function

    # @return [Array<String>, nil]
    # @raise [Invalid]
    def normalize(value)
      return nil if value.nil?
      raise Invalid, "a tool limit is a list of tool names" unless value.is_a?(Array)

      names = value.map { |name| name.is_a?(String) ? name.strip : raise(Invalid, "a tool name is a string") }
                   .reject(&:empty?).uniq
      raise Invalid, "a tool limit names at most #{MAX_TOOLS} tools" if names.size > MAX_TOOLS
      long = names.find { |name| name.length > MAX_NAME }
      raise Invalid, "tool name `#{long.truncate(40)}` is longer than #{MAX_NAME} characters" if long

      names
    end

    # Limits by server id, as an editor or the personal MCP sends them.
    # @return [Hash{Integer => Array<String>, nil}]
    # @raise [Invalid]
    def normalize_map(value)
      return {} if value.nil?
      value = value.to_unsafe_h if value.respond_to?(:to_unsafe_h)
      raise Invalid, "tool limits are an object keyed by MCP server id" unless value.is_a?(Hash)

      value.to_h do |id, tools|
        server_id = Integer(id.to_s, exception: false)
        raise Invalid, "`#{id.to_s.truncate(20)}` is not an MCP server id" unless server_id&.positive?

        [ server_id, normalize(tools) ]
      end
    end

    # The limits of the servers still listed: a copy that dropped a server, or found it
    # gone, drops its limit with it. A limit that cannot be read is kept as it is, for
    # the owner's validation to refuse.
    # @return [Hash{String => Array<String>}]
    def listed(limits, server_ids)
      ids = ResourceLink.ids(server_ids).to_set
      normalize_map(limits).each_with_object({}) do |(id, tools), kept|
        kept[id.to_s] = tools if ids.include?(id) && !tools.nil?
      end
    rescue Invalid
      limits
    end

    # The tools every route allows: a route without a limit narrows nothing.
    # @return [Array<String>, nil]
    def intersect(*limits)
      limits = limits.compact
      return nil if limits.empty?

      limits.reduce { |allowed, limit| allowed & limit }
    end

    # The limits a session starts with, keyed by server id as a string.
    # @param server_ids [Array<Integer>] the servers the session gets
    # @param route_limits [Array<Hash{Integer => Array<String>}>] each route's limits
    def combine(server_ids, *route_limits)
      server_ids.each_with_object({}) do |id, limits|
        limit = intersect(*route_limits.map { |route| route[id] })
        limits[id.to_s] = limit unless limit.nil?
      end
    end

    # The tools of `server` the session may call; nil means every tool. A stored limit
    # that is not a list of names allows nothing.
    # @return [Array<String>, nil]
    def for(session, server)
      limits = session.mcp_tool_limits
      return [] unless limits.is_a?(Hash)
      return nil unless limits.key?(server.id.to_s)

      limit = limits[server.id.to_s]
      limit.is_a?(Array) ? limit.grep(String) : []
    end

    def limited?(session, server) = !self.for(session, server).nil?

    # Why a limit cannot be set on the servers `limits` names, or nil when it can.
    def unlimitable_error(limits)
      ids = normalize_map(limits).reject { |_, tools| tools.nil? }.keys
      names = MCPServer.where(id: ids).reject { |server| limitable?(server) }.map(&:name)
      return nil if names.empty?

      "#{names.to_sentence} #{names.one? ? 'is' : 'are'} not a remote MCP server on the http transport, " \
        "so #{names.one? ? 'it' : 'they'} cannot take a tool limit"
    rescue Invalid => e
      e.message
    end

    # Whether an editor offers a limit for the server. Only the streamable HTTP transport
    # can answer a refused call as a tool result; a stdio server runs inside the container.
    def limitable?(server) = server.transport.to_s == "http"
  end
end
