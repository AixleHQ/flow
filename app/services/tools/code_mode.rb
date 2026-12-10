# frozen_string_literal: true

require "mini_racer"

module Tools
  # Code mode for the personal MCP server: the agent sends one JavaScript async function body that
  # calls the user's tools as `await flow.<tool>(args)`, and gets back only what that body returns.
  # A loop over fifty runs then costs the agent one tool call and the lines it keeps, instead of
  # fifty results in its context.
  #
  # Every run gets a fresh V8 isolate (mini_racer) with no require, fetch, process or timers: the
  # only way out is `flow`, and each `flow` call goes through `invoke` — the tool's own handler, run
  # as the user, behind the same policies as a direct tools/call.
  class CodeMode
    TIMEOUT_MS = 30_000
    MAX_MEMORY = 64.megabytes
    MAX_CALLS = 200
    MAX_OUTPUT = 40_000

    # `tools` names each call that reached a handler, in order.
    Result = Data.define(:value, :logs, :calls, :tools, :error)

    PRELUDE = <<~'JS'
      const __logs = [];
      const __fmt = (v) => (typeof v === "string" ? v : JSON.stringify(v));
      const __log = (...args) => { __logs.push(args.map(__fmt).join(" ")); };
      globalThis.console = Object.freeze({ log: __log, info: __log, warn: __log, error: __log, debug: __log });
      globalThis.flow = new Proxy({}, {
        get(_target, name) {
          if (typeof name !== "string" || name === "then") return undefined;
          return async (args) => {
            const reply = JSON.parse(__flow_call(name, JSON.stringify(args ?? {})));
            if ("error" in reply) throw new Error(reply.error);
            return reply.result;
          };
        },
      });
      // Every tool is also a global (`await list_projects({})`): a model that calls one without
      // having read the `flow.` form otherwise spends a turn on a ReferenceError. The script arrives
      // as a string argument and compiles as an async function body; a whole
      // `async () => { ... }` is called as is.
      const __AsyncFunction = (async () => {}).constructor;
      globalThis.__start = (names, code) => {
        for (const name of names) globalThis[name] = flow[name];
        const body = /^\s*async\s*(\(|function\b)/.test(code) ? `return await (${code})();` : code;
        __AsyncFunction(body)().then(
          (value) => { globalThis.__done = { ok: true, value: value === undefined ? null : value }; },
          (e) => { globalThis.__done = { ok: false, error: e && e.stack ? String(e.stack) : String(e) }; },
        );
      };
    JS

    # `invoke` is ->(definition, arguments) { handler result hash }; it may raise the handler's
    # user-facing errors, which reach the script as a thrown Error.
    def initialize(definitions:, invoke:, timeout_ms: TIMEOUT_MS)
      @definitions = definitions.index_by(&:name)
      @invoke = invoke
      @timeout_ms = timeout_ms
    end

    def run(code)
      @calls = 0
      @tools = []
      @deadline = monotonic_ms + @timeout_ms
      context = MiniRacer::Context.new(timeout: @timeout_ms, max_memory: MAX_MEMORY)
      context.attach("__flow_call", ->(name, args_json) { JSON.generate(call_tool(name.to_s, args_json.to_s)) })
      context.eval(PRELUDE)
      context.call("__start", @definitions.keys, code)
      done = JSON.parse(context.eval("JSON.stringify(globalThis.__done ?? null)") || "null")
      logs = JSON.parse(context.eval("JSON.stringify(__logs)"))

      if done.nil?
        result(logs: logs, error: "The script did not finish: something it awaited never settled.")
      elsif done["ok"]
        result(value: done["value"], logs: logs)
      else
        result(logs: logs, error: done["error"])
      end
    rescue MiniRacer::ScriptTerminatedError
      result(error: "The script ran past #{@timeout_ms / 1000} s and was stopped.")
    rescue MiniRacer::V8OutOfMemoryError
      result(error: "The script ran out of memory (#{MAX_MEMORY / 1.megabyte} MB).")
    rescue MiniRacer::EvalError => e
      result(error: e.message)
    ensure
      context&.dispose
    end

    private

    def result(value: nil, logs: [], error: nil)
      Result.new(value: value, logs: logs, calls: @calls, tools: @tools, error: error)
    end

    def call_tool(name, args_json)
      @calls += 1
      return { error: "Call limit reached: one script may make #{MAX_CALLS} tool calls." } if @calls > MAX_CALLS
      return { error: "Time limit reached." } if monotonic_ms > @deadline

      defn = @definitions[name]
      return { error: "No tool named #{name} here. search_tools lists the tools a script can call." } unless defn

      args = JSON.parse(args_json)
      return { error: "#{name} takes one object of arguments." } unless args.is_a?(Hash)

      problem = argument_problem(defn, args)
      return { error: "#{name}: #{problem}" } if problem

      @tools << name
      reply(name, @invoke.call(defn, args))
    rescue PersonalTools::Base::UnauthorizedError, PersonalTools::Base::NotFoundError,
           Versions::StaleVersion, Versions::InUse => e
      { error: "#{name}: #{e.message}" }
    rescue StandardError => e
      Rails.logger.error("[CodeMode] #{name} failed: #{e.class}: #{e.message}")
      { error: "#{name} failed: #{e.message}" }
    end

    # The same checks the MCP server runs on a direct tools/call, so a script cannot hand a handler
    # arguments its schema forbids.
    def argument_problem(defn, args)
      schema = MCP::Tool::InputSchema.new(defn.input_schema)
      missing = schema.missing_required_arguments(args.symbolize_keys)
      return "missing required #{missing.join(', ')}" if missing.any?

      schema.validate_arguments(args)
      nil
    rescue MCP::Tool::InputSchema::ValidationError => e
      e.message
    end

    def reply(name, result)
      stdout = (result[:stdout] || result["stdout"]).to_s
      if (result[:exit_code] || result["exit_code"]).to_i.zero?
        { result: parse(stdout) }
      else
        stderr = (result[:stderr] || result["stderr"]).to_s
        { error: "#{name}: #{[ stderr, stdout ].compact_blank.join("\n")}" }
      end
    end

    def parse(text)
      JSON.parse(text)
    rescue JSON::ParserError
      text
    end

    def monotonic_ms = Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)
  end
end
