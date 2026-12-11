# frozen_string_literal: true

require "test_helper"

# The sandbox itself, with the tool side replaced by an `invoke` the test owns: what a script can
# reach, what comes back, and where it is stopped.
class Tools::CodeModeTest < ActiveSupport::TestCase
  setup do
    @definitions = Tools::Registry.for_audience(:user).select { |d| %w[list_projects get_workflow_run].include?(d.name) }
    @calls = []
  end

  def code_mode(replies: {}, timeout_ms: Tools::CodeMode::TIMEOUT_MS)
    invoke = lambda do |defn, args|
      @calls << [ defn.name, args ]
      replies.fetch(defn.name) { { exit_code: 0, stdout: "{}", stderr: "" } }
    end
    Tools::CodeMode.new(definitions: @definitions, invoke: invoke, timeout_ms: timeout_ms)
  end

  test "a script calls tools, works on their parsed results and returns only what it keeps" do
    projects = { exit_code: 0, stdout: [ { id: 1, name: "A" }, { id: 2, name: "B" } ].to_json, stderr: "" }

    result = code_mode(replies: { "list_projects" => projects }).run(<<~JS)
      const projects = await flow.list_projects({});
      console.log("seen", projects.length);
      return projects.map((p) => p.name).join(",");
    JS

    assert_nil result.error
    assert_equal "A,B", result.value
    assert_equal [ "seen 2" ], result.logs
    assert_equal 1, result.calls
    assert_equal %w[list_projects], result.tools
    assert_equal [ [ "list_projects", {} ] ], @calls
  end

  test "a whole async arrow function runs as well as a body, and a tool answers to its bare name too" do
    assert_equal 3, code_mode.run("async () => 1 + 2").value

    code_mode.run("await list_projects({})")
    assert_equal [ [ "list_projects", {} ] ], @calls
  end

  test "a tool's error is thrown into the script, which may catch it" do
    failing = { exit_code: 1, stdout: "", stderr: "Run not found in this project" }

    result = code_mode(replies: { "get_workflow_run" => failing }).run(<<~JS)
      try { await flow.get_workflow_run({ project_id: 1, run_id: 9 }); }
      catch (e) { return e.message; }
    JS

    assert_equal "get_workflow_run: Run not found in this project", result.value
  end

  test "only the given tools are reachable, and arguments are checked against the tool's schema first" do
    unknown = code_mode.run("await flow.cancel_workflow_run({ project_id: 1, run_id: 1 })")
    assert_match(/No tool named cancel_workflow_run/, unknown.error)

    missing = code_mode.run("await flow.get_workflow_run({ project_id: 1 })")
    assert_match(/missing required run_id/, missing.error)

    mistyped = code_mode.run("await flow.get_workflow_run({ project_id: 'one', run_id: 1 })")
    assert_match(%r{/project_id}, mistyped.error)

    assert_empty @calls
  end

  test "the sandbox has no way out but flow" do
    result = code_mode.run("return [typeof fetch, typeof require, typeof process, typeof setTimeout, typeof std, typeof os]")

    assert_equal %w[undefined undefined undefined undefined undefined undefined], result.value
  end

  test "calls made together are answered together, and a call nobody awaits still runs" do
    together = code_mode.run(<<~JS)
      const [a, b] = await Promise.all([flow.list_projects({}), flow.get_workflow_run({ project_id: 1, run_id: 2 })]);
      flow.list_projects({});
      return [a, b];
    JS

    assert_equal [ {}, {} ], together.value
    assert_equal %w[list_projects get_workflow_run list_projects], together.tools
  end

  test "a script that waits on nothing that can settle is ended, not left hanging" do
    assert_equal Tools::CodeMode::UNSETTLED, code_mode.run("await new Promise(() => {}); return 1").error
  end

  test "a script that only computes leaves the other threads of the process running" do
    clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_millisecond) }
    gaps = []
    last = clock.call
    spinning = Thread.new { code_mode(timeout_ms: 600).run("while (true) {}") }
    while spinning.alive?
      now = clock.call
      gaps << (now - last)
      last = now
    end
    gaps << (clock.call - last)

    assert_match(/stopped/, spinning.value.error)
    assert_operator gaps.max, :<, 300, "the main thread waited #{gaps.max.round} ms for the GVL"
  end

  test "a script that runs out of memory is stopped" do
    result = code_mode.run("const parts = []; while (true) parts.push('x'.repeat(1 << 20));")

    assert_equal Tools::CodeMode::OUT_OF_MEMORY, result.error
  end

  test "a script is stopped at the time limit and at the call limit" do
    slow = code_mode(timeout_ms: 100).run("while (true) {}")
    assert_match(/stopped/, slow.error)

    busy = code_mode.run("for (let i = 0; i <= #{Tools::CodeMode::MAX_CALLS}; i++) await flow.list_projects({});")
    assert_match(/Call limit reached/, busy.error)
    assert_equal Tools::CodeMode::MAX_CALLS, @calls.size
  end

  test "a syntax error comes back as the error" do
    assert_match(/SyntaxError/, code_mode.run("return (").error)
  end
end
