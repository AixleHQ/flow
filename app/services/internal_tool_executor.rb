# frozen_string_literal: true

# Executes internal tools by resolving the handler class and running it.
#
# Handler resolution: Tool name → InternalTools::{name.classify}
#   e.g. "list_sub_steps" → InternalTools::ListSubSteps
class InternalToolExecutor
  class << self
    # @param tool [Tool] internal tool record
    # @param params [Hash] tool call parameters
    # @param session [TerminalSession] current session
    # @param mcp_server [MCPServer, nil] originating MCP server (managed/internal),
    #   when the tool was routed through one. Used by handlers that need to
    #   resolve a per-integration context (e.g. Coder MCP tools).
    # @return [Hash] { exit_code:, stdout:, stderr: }
    def execute(tool, params, session, mcp_server: nil)
      validate_params!(tool, params)
      handler_class = resolve_handler(tool)
      handler = handler_class.new(params: params || {}, session: session, mcp_server: mcp_server)
      Boards::Telemetry.track(tool: tool.name, caller_id: session.try(:id)) { handler.execute }
    rescue InternalTools::WorkflowContextError, Boards::Error => e
      { exit_code: 1, stdout: "", stderr: e.message }
    rescue StandardError => e
      unless Rails.env.test?
        Rails.logger.error("[InternalToolExecutor] #{tool.name} failed: #{e.class} — #{e.message}")
      end
      { exit_code: 1, stdout: "", stderr: "Internal tool error: #{e.message}" }
    end

    private

    def resolve_handler(tool)
      class_name = "InternalTools::#{tool.name.camelize}"
      class_name.constantize
    rescue NameError
      raise ArgumentError, "No handler found for internal tool '#{tool.name}' (expected #{class_name})"
    end

    def validate_params!(tool, params)
      schema = tool.input_schema
      return if schema.blank?

      required = schema["required"] || schema[:required] || []
      return if required.empty?

      params_keys = (params || {}).keys.map(&:to_s)
      answered = "InternalTools::#{tool.name.camelize}".safe_constantize.try(:answers_missing) || []
      missing = required.map(&:to_s) - params_keys - answered
      raise ArgumentError, "Missing required parameters: #{missing.join(', ')}" if missing.any?
    end
  end
end
