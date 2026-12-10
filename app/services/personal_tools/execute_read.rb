# frozen_string_literal: true

module PersonalTools
  # Execute limited to tools marked read-only, so a client can let it run unprompted.
  class ExecuteRead < Execute
    tool do
      display_name "Execute (read-only)"
      description "Run JavaScript that calls your read-only Flow tools and return only what it returns — " \
                  "for questions that would otherwise take many tool calls: going through every run, every " \
                  "task, every step. `code` is the body of an async function: call a tool as " \
                  "`await flow.<tool_name>({ ...args })` (it resolves to the tool's JSON result, and throws " \
                  "on its error), use plain JS to filter, join and count, and `return` the answer. " \
                  "`console.log` lines come back too. No network, files or timers; 30 s, 200 tool calls. " \
                  "search_tools gives each tool's arguments and result type."
      audience :user
      tags :code
      read_only
      param :code, type: :string, description: "Body of an async function. End with `return <answer>`.", required: true
    end

    private

    def callable_definitions
      super.select { |defn| defn.annotations["readOnlyHint"] == true }
    end
  end
end
