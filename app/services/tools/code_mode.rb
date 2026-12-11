# frozen_string_literal: true

require "quickjs"

module Tools
  # Code mode for the personal MCP server: the agent sends one JavaScript async function body that
  # calls the user's tools as `await flow.<tool>(args)`, and gets back only what that body returns.
  # A loop over fifty runs then costs the agent one tool call and the lines it keeps, instead of
  # fifty results in its context.
  #
  # Every run gets a fresh QuickJS VM with no require, fetch, std/os modules or timers: the only way
  # out is `flow`, and each `flow` call goes through `invoke` — the tool's own handler, run as the
  # user, behind the same policies as a direct tools/call.
  #
  # The VM has no Ruby callback. quickjs.rb holds the GVL for the whole evaluation on a VM with one
  # (`define_function`), so a script spinning in a loop would stall every Puma thread in the process.
  # Instead a `flow` call queues its request and the script waits; each `eval_code` round runs until
  # the script finishes or waits only on queued calls, Ruby answers them, and the next round settles
  # them. Pure evaluation runs with the GVL released.
  class CodeMode
    TIMEOUT_MS = 30_000
    # How long one round of JavaScript may compute between tool calls. The script as a whole keeps
    # TIMEOUT_MS, checked between rounds and before every call.
    SLICE_MS = 5_000
    MAX_MEMORY = 64.megabytes
    MAX_CALLS = 200
    MAX_OUTPUT = 40_000
    UNSETTLED = "The script did not finish: something it awaited never settled."
    OUT_OF_MEMORY = "The script ran out of memory (#{MAX_MEMORY / 1.megabyte} MB).".freeze

    # `tools` names each call that reached a handler, in order.
    Result = Data.define(:value, :logs, :calls, :tools, :error)

    PRELUDE = <<~'JS'
      const __logs = [];
      const __fmt = (v) => (typeof v === "string" ? v : JSON.stringify(v));
      const __log = (...args) => { __logs.push(args.map(__fmt).join(" ")); };
      globalThis.console = Object.freeze({ log: __log, info: __log, warn: __log, error: __log, debug: __log });

      const __queued = [];
      const __waiting = new Map();
      let __lastId = 0;
      let __wake = null;
      const __take = () => JSON.stringify({ done: globalThis.__done ?? null, calls: __queued.splice(0) });
      // Ends the round one microtask later, so calls made together (Promise.all) leave together.
      const __poke = () => {
        if (!__wake) return;
        const wake = __wake;
        __wake = null;
        Promise.resolve().then(wake);
      };
      globalThis.flow = new Proxy({}, {
        get(_target, name) {
          if (typeof name !== "string" || name === "then") return undefined;
          return (args) => new Promise((resolve, reject) => {
            const id = ++__lastId;
            __waiting.set(id, { resolve, reject });
            __queued.push({ id, name, args: JSON.stringify(args ?? {}) });
            __poke();
          });
        },
      });
      globalThis.__round = () =>
        globalThis.__done || __queued.length
          ? Promise.resolve().then(__take)
          : new Promise((resolve) => { __wake = () => resolve(__take()); });
      globalThis.__settle = (replies) => {
        for (const { id, reply } of JSON.parse(replies)) {
          const waiter = __waiting.get(id);
          __waiting.delete(id);
          if ("error" in reply) waiter.reject(new Error(reply.error));
          else waiter.resolve(reply.result);
        }
      };

      // Every tool is also a global (`await list_projects({})`): a model that calls one without
      // having read the `flow.` form otherwise spends a turn on a ReferenceError. The script
      // compiles as an async function body; a whole `async () => { ... }` is called as is.
      const __AsyncFunction = (async () => {}).constructor;
      const __finish = (done) => { globalThis.__done = done; __poke(); };
      // The body compiles two lines into its function: frames name the script's own lines.
      const __trace = (e) => [String(e), ...(e.stack ?? "").split("\n")
        .filter((line) => line.includes("<input>:"))
        .map((line) => line.replace(/\(<input>:(\d+)/, (_m, n) => `(script:${n - 2}`))].join("\n");
      globalThis.__start = () => {
        for (const name of __tool_names) globalThis[name] = flow[name];
        const body = /^\s*async\s*(\(|function\b)/.test(__script) ? `return await (${__script})();` : __script;
        __AsyncFunction(body)().then(
          (value) => __finish({ ok: true, value: value === undefined ? null : value }),
          (e) => __finish({ ok: false, error: e instanceof Error ? __trace(e) : String(e) }),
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
      vm = Quickjs::VM.new(memory_limit: MAX_MEMORY, timeout_msec: [ @timeout_ms, SLICE_MS ].min)
      vm.define_const(:__tool_names, @definitions.keys)
      vm.define_const(:__script, code)
      vm.eval_code(PRELUDE)
      done = drive(vm)
      logs = logs_of(vm)

      if vm.memory_poisoned?
        result(error: OUT_OF_MEMORY)
      elsif done.nil? || done["error"]&.start_with?("InternalError: interrupted")
        result(logs: logs, error: stopped)
      elsif done["ok"]
        result(value: done["value"], logs: logs)
      else
        result(logs: logs, error: done["error"])
      end
    rescue Quickjs::InterruptedError => e
      result(logs: logs_of(vm), error: e.message.include?("never settle") ? UNSETTLED : stopped)
    rescue Quickjs::RuntimeError => e
      raise unless vm
      return result(error: OUT_OF_MEMORY) if vm.memory_poisoned?

      result(logs: logs_of(vm), error: "#{e.class.name.demodulize}: #{e.message}")
    ensure
      vm&.dispose!
    end

    private

    # Runs the script round by round, answering the calls each round queued; nil once the deadline
    # passes with calls still waiting.
    def drive(vm)
      state = JSON.parse(vm.eval_code("__start(); await __round()"))
      while state["calls"].any?
        return if monotonic_ms > @deadline

        replies = state["calls"].map { |call| { id: call["id"], reply: call_tool(call["name"], call["args"]) } }
        state = JSON.parse(vm.eval_code("__settle(#{JSON.generate(JSON.generate(replies))}); await __round()"))
      end
      state["done"]
    end

    def stopped
      if monotonic_ms > @deadline
        "The script ran past #{seconds(@timeout_ms)} s and was stopped."
      else
        "The script computed for #{seconds([ @timeout_ms, SLICE_MS ].min)} s without calling a tool and was stopped."
      end
    end

    def seconds(ms) = (ms / 1000.0).round(1).to_s.delete_suffix(".0")

    def logs_of(vm)
      return [] if vm.nil? || vm.poisoned?

      JSON.parse(vm.eval_code("JSON.stringify(__logs)"))
    rescue Quickjs::RuntimeError
      []
    end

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
