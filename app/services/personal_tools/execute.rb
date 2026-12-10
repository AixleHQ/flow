# frozen_string_literal: true

module PersonalTools
  # Code mode, alongside the direct tools rather than instead of them: one call runs a script over
  # the user's own tools and returns only what the script keeps. See Tools::CodeMode.
  class Execute < Base
    CODE_MODE_TOOLS = %w[execute execute_read search_tools].freeze

    tool do
      display_name "Execute"
      description "Run JavaScript that calls your Flow tools and return only what it returns — for work that " \
                  "would otherwise take many tool calls: going through every run, every task, every step. " \
                  "`code` is the body of an async function: call a tool as `await flow.<tool_name>({ ...args })` " \
                  "(it resolves to the tool's JSON result, and throws on its error), use plain JS to filter, " \
                  "join and count, and `return` the answer. `console.log` lines come back too. No network, " \
                  "files or timers; 30 s, 200 tool calls. search_tools gives each tool's arguments and result " \
                  "type. This one can call every tool you have, writes included — prefer execute_read when " \
                  "the script only reads."
      audience :user
      tags :code
      destructive
      param :code, type: :string, description: "Body of an async function. End with `return <answer>`.", required: true
    end

    def execute
      code = params[:code].to_s
      return error("code is required") if code.blank?

      @callable = callable_definitions
      result = Tools::CodeMode.new(definitions: @callable, invoke: method(:invoke)).run(code)
      Rails.logger.info("[CodeMode] #{self.class.tool_definition.name} user=#{user.id} calls=#{result.calls} " \
                        "tools=#{tally(result.tools)} error=#{result.error.present?}")
      return { exit_code: 1, stdout: logs_text(result), stderr: failure(result) } if result.error

      { exit_code: 0, stdout: output(result), stderr: "" }
    end

    private

    def callable_definitions
      Tools::PersonalMCP.definitions_for(user).reject { |defn| CODE_MODE_TOOLS.include?(defn.name) }
    end

    def invoke(defn, args)
      defn.handler_class.new(params: args, user: user, pinned_project: pinned_project, session: session,
                             credential: @credential).execute
    end

    def output(result)
      text = [ logs_text(result).presence, JSON.generate(result.value) ].compact.join("\n")
      return text if text.length <= Tools::CodeMode::MAX_OUTPUT

      "#{text[0, Tools::CodeMode::MAX_OUTPUT]}\n... [truncated at #{Tools::CodeMode::MAX_OUTPUT} of " \
        "#{text.length} chars: return less — filter or count in the script]"
    end

    # A script that throws halfway keeps the writes it already made; the caller has to know which,
    # or a retry of the whole script makes them twice.
    def failure(result)
      read_only = @callable.select { |defn| defn.annotations["readOnlyHint"] == true }.map(&:name)
      writes = result.tools - read_only
      return result.error if writes.empty?

      "#{result.error}\nWrites made before it stopped, which stay made: #{tally(writes)}."
    end

    def tally(names)
      names.tally.map { |name, count| count > 1 ? "#{name} ×#{count}" : name }.join(", ")
    end

    def logs_text(result)
      result.logs.join("\n")
    end
  end
end
