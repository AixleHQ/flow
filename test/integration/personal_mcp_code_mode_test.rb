# frozen_string_literal: true

require "test_helper"

# Code mode over the personal MCP: execute_read / execute run a script as the user, beside the
# direct tools, and the tools that declare `returns` carry an outputSchema their results satisfy.
class PersonalMCPCodeModeTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :with_company)
    @project = create(:project, company: @user.companies.first, owner: @user)
    @workflow = create(:workflow, scope: @project, name: "Nightly")
    @step = create(:step, workflow: @workflow, name: "Build", position: 1)
    @failed = @workflow.runs.create!(project: @project, user: @user, state: "failed")
    @failed.step_runs.create!(step: @step, state: "failed", error_message: "exit 1",
                              terminal_session: create(:terminal_session, :failed, user: @user, project: @project,
                                                                                    session_type: "workflow_step"))
    @workflow.runs.create!(project: @project, user: @user, state: "completed")
    @token = @user.regenerate_mcp_token!
  end

  def rpc(method, params = {})
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method: method, params: params }.to_json,
                 headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                            "Authorization" => "Bearer #{@token}" }
    response.parsed_body
  end

  def call_tool(name, args) = rpc("tools/call", { name: name, arguments: args })["result"]
  def text(result) = result["content"].map { |c| c["text"] }.join("\n")

  test "execute_read answers a question across runs in one call" do
    script = <<~JS
      const page = await flow.list_workflow_runs({ project_id: #{@project.id}, limit: 100 });
      const failed = page.runs.filter((r) => r.state === "failed");
      const run = await flow.get_workflow_run({ project_id: #{@project.id}, run_id: failed[0].id });
      const step = await flow.get_step_run({ project_id: #{@project.id}, step_run_id: run.step_runs[0].id });
      return { total: page.total, failed: failed.length, step: step.step, error: step.error_message };
    JS

    result = call_tool("execute_read", { code: script })

    assert_not result["isError"], text(result)
    assert_equal({ "total" => 2, "failed" => 1, "step" => "Build", "error" => "exit 1" }, JSON.parse(text(result)))
  end

  test "execute_read reaches no write tool, and no tool the user switched off" do
    write = call_tool("execute_read", { code: "await flow.cancel_workflow_run({ project_id: #{@project.id}, run_id: #{@failed.id} })" })
    assert result_error?(write)
    assert_match(/No tool named cancel_workflow_run/, text(write))
    assert_equal "failed", @failed.reload.state

    @user.update!(mcp_enabled_tools: %w[execute_read list_projects])
    off = call_tool("execute_read", { code: "await flow.list_workflow_runs({ project_id: #{@project.id} })" })
    assert_match(/No tool named list_workflow_runs/, text(off))
  end

  test "execute makes a change to many records in one call, as the user" do
    script = <<~JS
      const ids = [];
      for (const name of ["Lint", "Test", "Package"]) {
        const sub = await flow.create_sub_step({ project_id: #{@project.id}, workflow_id: #{@workflow.id},
                                                 step_id: #{@step.id}, name, instructions: `Run ${name}.` });
        ids.push(sub.id);
      }
      return ids.length;
    JS

    result = call_tool("execute", { code: script })

    assert_not result["isError"], text(result)
    assert_equal "3", text(result)
    assert_equal %w[Lint Test Package], @step.sub_steps.order(:position).pluck(:name)
  end

  test "a script that throws after a write keeps it and says so" do
    script = <<~JS
      await flow.create_sub_step({ project_id: #{@project.id}, workflow_id: #{@workflow.id}, step_id: #{@step.id},
                                   name: "Lint" });
      await flow.list_workflow_runs({ project_id: #{@project.id} });
      throw new Error("stopped on purpose");
    JS

    result = call_tool("execute", { code: script })

    assert result_error?(result)
    assert_match(/stopped on purpose/, text(result))
    assert_match(/Writes made before it stopped, which stay made: create_sub_step\.$/, text(result))
    assert_equal [ "Lint" ], @step.sub_steps.pluck(:name)
  end

  test "the server tells a client when to reach for a script, and for writes only while execute is on" do
    instructions = rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {},
                                       clientInfo: { name: "test", version: "1" } })["result"]["instructions"]
    assert_includes instructions, "one `execute_read` call"
    assert_includes instructions, "`execute` adds write tools"

    @user.update!(mcp_enabled_tools: %w[execute_read search_tools list_projects])
    instructions = rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {},
                                       clientInfo: { name: "test", version: "1" } })["result"]["instructions"]
    assert_includes instructions, "one `execute_read` call"
    assert_not_includes instructions, "`execute` adds write tools"
  end

  test "search_tools declares a tool's arguments and, from its outputSchema, its result" do
    declared = text(call_tool("search_tools", { names: [ "get_step_run" ] }))

    assert_match(/^declare namespace flow \{/, declared)
    assert_match(/function get_step_run\(args: \{/, declared)
    assert_match(/step_run_id: number;/, declared)
    assert_match(/Promise<\{ id: number; workflow_run_id: number;/, declared)
    assert_match(/type StepRunSession = \{/, declared)

    searched = text(call_tool("search_tools", { query: "list workflow runs" }))
    assert_match(/function list_workflow_runs\(/, searched)
    assert_operator searched.scan(/^function /).size, :<=, PersonalTools::SearchTools::DECLARED
    assert_match(%r{^// \w+: }, searched)
  end

  test "a tool that declares returns lists an outputSchema and answers with structuredContent that meets it" do
    listed = rpc("tools/list")["result"]["tools"].index_by { |t| t["name"] }
    assert listed["get_step_run"].key?("outputSchema")
    assert_not listed["search_tools"].key?("outputSchema")

    step_run = @failed.step_runs.first
    { "list_workflow_runs" => { project_id: @project.id },
      "get_workflow_run" => { project_id: @project.id, run_id: @failed.id },
      "get_step_run" => { project_id: @project.id, step_run_id: step_run.id } }.each do |name, args|
      result = call_tool(name, args)
      schema = MCP::Tool::OutputSchema.new(listed[name]["outputSchema"])

      assert_nothing_raised { schema.validate_result(result["structuredContent"]) }
      assert_equal JSON.parse(text(result)), result["structuredContent"], name
    end
  end

  private

  def result_error?(result) = result["isError"] == true
end
