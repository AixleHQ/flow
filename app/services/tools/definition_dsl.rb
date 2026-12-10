# frozen_string_literal: true

module Tools
  # Class-level DSL for declaring a platform tool on its handler class:
  #
  #   module InternalTools
  #     class ChatPostMessage < Base
  #       tool do
  #         display_name "Chat Post Message"
  #         description  "Send a message to Slack or Microsoft Teams..."
  #         tags         :messaging, :chat
  #         inject_when  :workflow_step_session
  #         requires_integration :chat
  #         param :text, type: :string, description: "Message text."
  #       end
  #     end
  #   end
  #
  # Writing the class IS the registration — Tools::Registry discovers every
  # InternalTools::Base descendant with a tool block. There is no seed file
  # and no registration call to forget.
  module DefinitionDSL
    def tool(&block)
      builder = Builder.new(default_tool_name)
      builder.instance_eval(&block)
      @tool_config = builder.to_h.merge(handler_class_name: name)
    end

    def tool_defined?
      instance_variable_defined?(:@tool_config) && @tool_config
    end

    def tool_definition
      Definition.new(**@tool_config)
    end

    # Inverse of InternalToolExecutor's name.camelize convention.
    def default_tool_name
      name.demodulize.underscore
    end

    class Builder
      def initialize(name)
        @h = {
          name: name,
          tags: [],
          inject_rules: [],
          audience: :session,
          user_attachable: true,
          input_schema: { "type" => "object", "properties" => {}, "required" => [] }
        }
      end

      def name(value) = @h[:name] = value.to_s
      def display_name(value) = @h[:display_name] = value
      def description(value) = @h[:description] = value
      def tags(*values) = @h[:tags] = values

      def inject_when(*rules)
        unknown = rules.map(&:to_sym) - InjectionRules::RULES.keys
        raise ArgumentError, "Unknown injection rule(s): #{unknown.join(', ')}" if unknown.any?

        @h[:inject_rules] = rules
      end

      def requires_integration(provider) = @h[:requires_integration] = provider

      # Opt in to the legacy GitHub repository expansion in Tools::CallExecutor:
      # a `repository_id` argument is replaced by REPO / GITHUB_TOKEN / BRANCH
      # before the handler runs. Declared rather than inferred from the argument
      # name — see the comment on CallExecutor#resolve_repository_params. Native
      # provider handlers (Azure DevOps) declare nothing and receive their own
      # arguments untouched.
      def repository_binding(value) = @h[:repository_binding] = value.to_sym

      # :session (default) — served inside terminal sessions, materialized as
      # a shadow row. :user — served only by the personal (token) MCP server,
      # never materialized, never injected, never in pickers.
      def audience(value) = @h[:audience] = value.to_sym

      # Escape hatch for availability conditions beyond integration presence;
      # AND-ed after the requires_integration check.
      def availability(callable = nil, &block) = @h[:availability] = callable || block

      def unavailable_message(value) = @h[:unavailable_message] = value
      def user_attachable(value) = @h[:user_attachable] = value

      # MCP behavior annotations (spec 2025-03-26+): serialized on the wire so
      # clients can drive confirmation policies. Untrusted display hints by
      # spec — never a security control.
      def read_only(value = true) = annotations["readOnlyHint"] = value
      def destructive(value = true) = annotations["destructiveHint"] = value
      def idempotent(value = true) = annotations["idempotentHint"] = value
      def open_world(value = true) = annotations["openWorldHint"] = value

      def annotations = @h[:annotations] ||= {}

      # Keep the tool in the model's initial tool list where the client would otherwise
      # defer it behind tool search (Tools::MCPRequestHandler::ALWAYS_LOAD_META).
      def always_load(value = true) = @h[:always_load] = value

      # Raw JSON-Schema hash, used verbatim (normalized to the JSON type
      # system — symbol keys and values become strings). For simple shapes
      # prefer the param sugar below.
      def input_schema(schema) = @h[:input_schema] = schema.as_json

      # Sugar compiling to JSON Schema:
      #   param :status, type: :string, enum: %w[open closed], required: true
      def param(param_name, type:, description: nil, required: false, enum: nil, items: nil, default: nil)
        prop = { "type" => type.to_s }
        prop["description"] = description if description
        prop["enum"] = enum if enum
        prop["items"] = items.deep_stringify_keys if items
        prop["default"] = default unless default.nil?

        @h[:input_schema]["properties"][param_name.to_s] = prop
        @h[:input_schema]["required"] << param_name.to_s if required
        prop
      end

      # What the tool returns, compiled into its MCP outputSchema by `bin/rails tools:output_schemas`
      # (spec forms: Tools::OutputSchemas):
      #   returns "ToolOutputs::StepRunResource"
      #   returns project_id: :integer, has_more: :boolean, next_offset: optional(:integer?),
      #           runs: [ "ToolOutputs::WorkflowRunRowResource" ]
      def returns(spec) = @h[:output_spec] = spec

      def optional(spec) = OutputSchemas::Optional.new(spec)
      def nullable(spec) = OutputSchemas::Nullable.new(spec)
      def all_of(*specs) = OutputSchemas::AllOf.new(specs)
      def enum(*values) = OutputSchemas::Enum.new(values)

      def to_h = @h
    end
  end
end
