# frozen_string_literal: true

require "test_helper"

class PersonalMCPWorkflowsTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @token = @user.regenerate_mcp_token!
  end

  def call_tool(name, args = {}, token: @token)
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call",
                   params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json",
                    "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{token}" }
    response.parsed_body
  end

  def payload(body) = JSON.parse(body.dig("result", "content").first["text"])
  def error?(body) = body.dig("result", "isError")
  def text(body) = body.dig("result", "content").map { |c| c["text"] }.join(" ")

  test "a step's and a workflow's tool limits are read and written, and refused on a server that runs in the container" do
    tracker = create(:mcp_server, :custom, scope: @project, transport: :http, url: "https://tracker.example.com/mcp")
    local = create(:mcp_server, :custom, :stdio_transport, scope: @project, name: "local", command: "npx",
                                                               args: [ "-y", "local-mcp-server@0.1.2" ])
    step = create(:step, workflow: @workflow, mcp_server_ids: [ tracker.id, local.id ])
    step_args = { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id }

    updated = call_tool("update_workflow_step", step_args.merge(mcp_tool_limits: { tracker.id.to_s => %w[search_issues] }))
    assert_not error?(updated), text(updated)
    assert_equal({ tracker.id.to_s => %w[search_issues] }, payload(call_tool("get_workflow_step", step_args))["mcp_tool_limits"])

    refused = call_tool("update_workflow_step", step_args.merge(mcp_tool_limits: { local.id.to_s => %w[read] }))
    assert error?(refused)
    assert_match(/local is not a remote MCP server/, text(refused))

    base = call_tool("update_workflow", { project_id: @project.id, workflow_id: @workflow.id,
                                          base_mcp_server_ids: [ tracker.id ],
                                          base_mcp_tool_limits: { tracker.id.to_s => %w[search_issues get_issue] } })
    assert_not error?(base), text(base)
    workflow = payload(call_tool("get_workflow", { project_id: @project.id, workflow_id: @workflow.id }))
    assert_equal({ tracker.id.to_s => %w[search_issues get_issue] }, workflow["base_mcp_tool_limits"])
    assert_equal({ tracker.id.to_s => %w[search_issues] }, workflow["steps"].sole["mcp_tool_limits"])
  end

  test "list_workflows lists project-visible workflows" do
    names = payload(call_tool("list_workflows", { project_id: @project.id }))["workflows"].map { |w| w["name"] }
    assert_includes names, @workflow.name
  end

  test "list_workflows counts steps with a single grouped query" do
    other = create(:workflow, scope: @project)
    create(:step, workflow: other)
    create(:step, workflow: @workflow)

    assert_queries_match(/GROUP BY "steps"\."workflow_id"/, count: 1) do
      call_tool("list_workflows", { project_id: @project.id })
    end
  end

  test "create_workflow then get_workflow and create_workflow_step" do
    created = payload(call_tool("create_workflow", { project_id: @project.id, name: "Built by MCP" }))
    wf_id = created["id"]
    assert Workflow.exists?(wf_id)

    step_body = call_tool("create_workflow_step",
                          { project_id: @project.id, workflow_id: wf_id, name: "Step 1", instructions: "do it" })
    assert_not error?(step_body)

    detail = payload(call_tool("get_workflow", { project_id: @project.id, workflow_id: wf_id }))
    assert_equal 1, detail["steps_count"]
    assert_equal "Step 1", detail["steps"].first["name"]
  end

  test "update_workflow edits name, description and base resources, and get_workflow reports them" do
    tool = create(:tool, scope: @project)
    skill = create(:skill, scope: @project)
    server = create(:mcp_server, scope: @project)
    asset = create(:asset, scope: @project)

    updated = payload(call_tool("update_workflow",
                                { project_id: @project.id, workflow_id: @workflow.id,
                                  name: "Renamed", description: "new description",
                                  base_tool_ids: [ tool.id ], base_skill_ids: [ skill.id ],
                                  base_mcp_server_ids: [ server.id ],
                                  base_asset_ids: [ asset.id ],
                                  inherit_all_project_resources: true }))
    assert_equal "Renamed", updated["name"]
    assert_includes updated["updated_fields"], "base_tool_ids"

    detail = payload(call_tool("get_workflow", { project_id: @project.id, workflow_id: @workflow.id }))
    assert_equal "Renamed", detail["name"]
    assert_equal "new description", detail["description"]
    assert_equal [ tool.id ], detail["base_tool_ids"]
    assert_equal [ skill.id ], detail["base_skill_ids"]
    assert_equal [ server.id ], detail["base_mcp_server_ids"]
    assert_equal [ asset.id ], detail["base_asset_ids"]
    assert detail["inherit_all_project_resources"]

    nothing = call_tool("update_workflow", { project_id: @project.id, workflow_id: @workflow.id })
    assert error?(nothing)
    assert_match(/no fields/i, text(nothing))
  end

  # The flag lives in the config JSON, which does no ActiveRecord casting: stored
  # unconverted, a false would land as a truthy value and quietly grant every
  # step every resource in the project.
  test "update_workflow turns inherit_all_project_resources back off" do
    @workflow.merge_config!(inherit_all_project_resources: true)

    updated = payload(call_tool("update_workflow",
                                { project_id: @project.id, workflow_id: @workflow.id,
                                  inherit_all_project_resources: false }))

    assert_not updated["inherit_all_project_resources"]
    assert_not @workflow.reload.inherit_all_project_resources
  end

  test "get_workflow returns long instructions in full and get_workflow_step adds the wiring" do
    long = "x" * 900
    agent = create(:agent, scope: @project)
    tool = create(:tool, scope: @project)
    repository = create(:repository, scope: @project)
    step = create(:step, workflow: @workflow, instructions: long, agent: agent,
                         tool_ids: [ tool.id ], bmad_enabled: true,
                         repository_ids: [ repository.id ], max_retries: 2)
    create(:sub_step, step: step, name: "check A", instructions: long)

    listed = payload(call_tool("get_workflow", { project_id: @project.id, workflow_id: @workflow.id }))["steps"].first
    assert_equal long, listed["instructions"]
    assert_equal long, listed["sub_steps"].first["instructions"]

    full = payload(call_tool("get_workflow_step",
                             { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id }))
    assert_equal long, full["instructions"]
    assert_equal long, full["sub_steps"].first["instructions"]
    assert_equal agent.id, full.dig("agent", "id")
    assert_equal [ tool.id ], full["tool_ids"]
    assert full["bmad_enabled"]
    assert_equal [ repository.id ], full["repository_ids"]
    assert_equal 2, full["max_retries"]
    assert_equal "fail", full["on_failure"]
    assert_equal "never", full["skip_policy"]
  end

  test "create_workflow_step wires agent, tools, skills, servers, deps and flags in one call" do
    first = payload(call_tool("create_workflow_step",
                              { project_id: @project.id, workflow_id: @workflow.id, name: "S1" }))
    agent = create(:agent, scope: @project)
    tool = create(:tool, scope: @project)
    skill = create(:skill, scope: @project)
    server = create(:mcp_server, scope: @project)

    created = payload(call_tool("create_workflow_step",
                                { project_id: @project.id, workflow_id: @workflow.id, name: "S2",
                                  instructions: "do it", agent_id: agent.id,
                                  tool_ids: [ tool.id ], skill_ids: [ skill.id ],
                                  mcp_server_ids: [ server.id ], depends_on_step_ids: [ first["id"] ],
                                  bmad_enabled: true, allow_non_interactive: true }))

    step = Step.find(created["id"])
    assert_equal agent.id, step.agent_id
    assert_equal [ tool.id ], step.tool_ids
    assert_equal [ skill.id ], step.skill_ids
    assert_equal [ server.id ], step.mcp_server_ids
    assert_equal [ first["id"] ], step.depends_on_step_ids
    assert step.bmad_enabled
    assert step.allow_non_interactive
  end

  test "workflow step tools create and update resources, file specs and execution policies" do
    workflow_args = { project_id: @project.id, workflow_id: @workflow.id }
    attributes = {
      repository_ids: [ create(:repository, scope: @project).id ],
      asset_ids: [ create(:asset, scope: @project).id ],
      input_asset_specs: [ { name: "brief.md", required: true } ],
      output_asset_specs: [ { name: "reports/*.md", required: true } ],
      on_failure: "retry", max_retries: 5, skip_policy: "if_outputs_exist"
    }
    keys = attributes.keys.map(&:to_s)

    created = call_tool("create_workflow_step", workflow_args.merge(attributes, name: "Report"))
    assert_not error?(created)
    assert_equal attributes.as_json, payload(created).slice(*keys)
    step_args = workflow_args.merge(step_id: payload(created).fetch("id"))
    assert_equal attributes.as_json, payload(call_tool("get_workflow_step", step_args)).slice(*keys)

    replacement = {
      repository_ids: [ create(:repository, scope: @project).id ],
      asset_ids: [ create(:asset, scope: @project).id ],
      input_asset_specs: [],
      output_asset_specs: [ { name: "summary.md", required: false } ],
      on_failure: "skip", max_retries: 0, skip_policy: "never"
    }
    updated = call_tool("update_workflow_step", step_args.merge(replacement))
    assert_not error?(updated)
    assert_equal keys.sort, payload(updated).fetch("updated_fields").sort
    assert_equal replacement.as_json, payload(call_tool("get_workflow_step", step_args)).slice(*keys)

    cleared = call_tool("update_workflow_step", step_args.merge(repository_ids: [], asset_ids: [], output_asset_specs: []))
    assert_not error?(cleared)
    expected = replacement.merge(repository_ids: [], asset_ids: [], output_asset_specs: [])
    assert_equal expected.as_json, payload(call_tool("get_workflow_step", step_args)).slice(*keys)

    [ PersonalTools::CreateWorkflowStep, PersonalTools::UpdateWorkflowStep ].each do |tool|
      assert_empty keys - tool.tool_definition.input_schema.fetch("properties").keys
    end
  end

  test "workflow step tools require string output name patterns" do
    workflow_args = { project_id: @project.id, workflow_id: @workflow.id }
    invalid_specs = [ { name_pattern: 42 } ]

    assert_no_difference("Step.count") do
      invalid = call_tool("create_workflow_step",
                          workflow_args.merge(name: "Invalid pattern", output_asset_specs: invalid_specs))
      assert error?(invalid)
      assert_match(/name_pattern/, text(invalid))
    end

    specs = [ { name_pattern: "^report-[0-9]+[.]md$" } ]
    created = call_tool("create_workflow_step", workflow_args.merge(name: "Report", output_asset_specs: specs))
    assert_not error?(created)
    step_args = workflow_args.merge(step_id: payload(created).fetch("id"))

    invalid = call_tool("update_workflow_step", step_args.merge(output_asset_specs: invalid_specs))
    assert error?(invalid)
    assert_match(/name_pattern/, text(invalid))
    assert_equal specs.as_json, payload(call_tool("get_workflow_step", step_args))["output_asset_specs"]
  end

  test "workflow step tools reject unsupported asset spec fields" do
    step = create(:step, workflow: @workflow)
    workflow_args = { project_id: @project.id, workflow_id: @workflow.id }
    invalid_specs = {
      input_asset_specs: [ { name_pattern: "^report-[0-9]+[.]md$" } ],
      output_asset_specs: [ { name: "report.md", unknown_field: true } ]
    }

    invalid_specs.each do |key, specs|
      assert_no_difference("Step.count") do
        result = call_tool("create_workflow_step", workflow_args.merge(name: "Invalid spec", key => specs))
        assert error?(result)
      end

      result = call_tool("update_workflow_step", workflow_args.merge(step_id: step.id, key => specs))
      assert error?(result)
    end
  end

  test "workflow step tools reject retry counts outside zero through MAX_RETRIES" do
    step = create(:step, workflow: @workflow, max_retries: 2)
    workflow_args = { project_id: @project.id, workflow_id: @workflow.id }

    [ -1, Step::MAX_RETRIES + 1 ].each do |max_retries|
      assert_no_difference("Step.count") do
        result = call_tool("create_workflow_step", workflow_args.merge(name: "Invalid retry count", max_retries: max_retries))
        assert error?(result)
      end

      result = call_tool("update_workflow_step", workflow_args.merge(step_id: step.id, max_retries: max_retries))
      assert error?(result)
    end

    assert_equal 2, step.reload.max_retries
  end

  test "workflow step tools refuse repository and asset ids from another project" do
    other_project = create(:project, company: @company, owner: @user)
    step = create(:step, workflow: @workflow)
    workflow_args = { project_id: @project.id, workflow_id: @workflow.id }
    foreign_ids = { repository_ids: [ create(:repository, scope: other_project).id ],
                    asset_ids: [ create(:asset, scope: other_project).id ] }

    foreign_ids.each do |key, ids|
      created = call_tool("create_workflow_step", workflow_args.merge(name: "Foreign resource", key => ids))
      assert error?(created)
      assert_match(/outside this project/, text(created))

      updated = call_tool("update_workflow_step", workflow_args.merge(step_id: step.id, name: "Must fail", key => ids))
      assert error?(updated)
      assert_match(/outside this project/, text(updated))
    end
    assert_equal [ [], [] ], [ step.reload.repository_ids, step.asset_ids ]
    assert_not_equal "Must fail", step.name
  end

  test "AWS roles attach to a step and to the workflow's base list, and read back" do
    integration = create(:integration, :cloud_access, company: @company, project: @project)
    role = create(:aws_oidc_role, integration: integration)
    foreign = create(:aws_oidc_role)
    workflow_args = { project_id: @project.id, workflow_id: @workflow.id }

    created = payload(call_tool("create_workflow_step",
                                workflow_args.merge(name: "Diagnose", instructions: "read the logs",
                                                    aws_oidc_role_ids: [ role.id ])))
    assert_equal [ role.id ], created["aws_oidc_role_ids"]

    refused = call_tool("update_workflow_step", workflow_args.merge(step_id: created["id"], aws_oidc_role_ids: [ foreign.id ]))
    assert error?(refused)
    assert_match(/outside this project/, text(refused))
    read_back = payload(call_tool("get_workflow_step", workflow_args.merge(step_id: created["id"])))
    assert_equal [ role.id ], read_back["aws_oidc_role_ids"]

    updated = payload(call_tool("update_workflow", workflow_args.merge(base_aws_oidc_role_ids: [ role.id ])))
    assert_equal [ role.id ], updated["base_aws_oidc_role_ids"]
    assert_equal [ role.id ], payload(call_tool("get_workflow", workflow_args))["base_aws_oidc_role_ids"]
  end

  test "update_workflow_step toggles bmad_enabled and allow_non_interactive" do
    step = create(:step, workflow: @workflow)

    body = call_tool("update_workflow_step",
                     { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id,
                       bmad_enabled: true, allow_non_interactive: true })
    assert_not error?(body)
    assert_includes payload(body)["updated_fields"], "bmad_enabled"

    step.reload
    assert step.bmad_enabled
    assert step.allow_non_interactive
  end

  test "workflow step runtime creates, updates, clears and reads back without changing other fields" do
    agent = create(:agent, scope: @project)
    tool = create(:tool, scope: @project)
    created = payload(call_tool("create_workflow_step",
                                { project_id: @project.id, workflow_id: @workflow.id, name: "Runtime step",
                                  instructions: "keep me", agent_id: agent.id, tool_ids: [ tool.id ],
                                  required_agent_runtime: "claude_code" }))

    assert_equal "claude_code", created["required_agent_runtime"]
    step = Step.find(created["id"])
    original = step.attributes.slice("name", "instructions", "agent_id", "tool_ids", "skill_ids",
                                     "mcp_server_ids", "config_item_ids", "depends_on_step_ids",
                                     "bmad_enabled", "allow_non_interactive")

    updated = payload(call_tool("update_workflow_step",
                                { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id,
                                  required_agent_runtime: "codex" }))
    assert_equal [ "required_agent_runtime" ], updated["updated_fields"]
    assert_equal original, step.reload.attributes.slice(*original.keys)

    read_back = payload(call_tool("get_workflow_step",
                                  { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id }))
    assert_equal "codex", read_back["required_agent_runtime"]

    payload(call_tool("update_workflow_step",
                      { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id,
                        required_agent_runtime: nil }))
    assert_nil step.reload.required_agent_runtime
  end

  test "workflow step runtime schema and persistence reject unsupported values" do
    create_schema = PersonalTools::CreateWorkflowStep.tool_definition.input_schema
    update_schema = PersonalTools::UpdateWorkflowStep.tool_definition.input_schema

    [ create_schema, update_schema ].each do |schema|
      runtime = schema.dig("properties", "required_agent_runtime")
      assert_equal %w[string null], runtime["type"]
      assert_equal Step::SUPPORTED_AGENT_RUNTIMES + [ nil ], runtime["enum"]
    end

    invalid = call_tool("create_workflow_step",
                        { project_id: @project.id, workflow_id: @workflow.id, name: "Bad runtime",
                          required_agent_runtime: "unsupported" })
    assert error?(invalid)
    assert_match(/required_agent_runtime/, text(invalid))

    step = create(:step, workflow: @workflow)
    assert_not step.update(required_agent_runtime: "unsupported")
  end

  test "workflow step reasoning effort creates, updates, clears and reads back" do
    created = payload(call_tool("create_workflow_step",
                                { project_id: @project.id, workflow_id: @workflow.id, name: "Review",
                                  required_agent_runtime: "kiro_cli", preferred_model: "claude-opus-5.5",
                                  reasoning_effort: "high" }))
    assert_equal "high", created["reasoning_effort"]
    step = Step.find(created["id"])

    updated = payload(call_tool("update_workflow_step",
                                { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id,
                                  reasoning_effort: "max" }))
    assert_equal [ "reasoning_effort" ], updated["updated_fields"]

    read_back = payload(call_tool("get_workflow_step",
                                  { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id }))
    assert_equal "max", read_back["reasoning_effort"]

    payload(call_tool("update_workflow_step",
                      { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id, reasoning_effort: nil }))
    assert_nil step.reload.reasoning_effort
  end

  test "how a workflow step's sessions run creates, updates, clears and reads back" do
    created = payload(call_tool("create_workflow_step",
                                { project_id: @project.id, workflow_id: @workflow.id, name: "Review", interface: "chat" }))
    assert_equal "chat", created["interface"]
    step = Step.find(created["id"])

    payload(call_tool("update_workflow_step",
                      { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id, interface: "terminal" }))
    read_back = payload(call_tool("get_workflow_step",
                                  { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id }))
    assert_equal "terminal", read_back["interface"]

    payload(call_tool("update_workflow_step",
                      { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id, interface: nil }))
    assert_nil step.reload.interface
  end

  test "workflow step runner creates, updates, clears and reads back, and is refused without external runners" do
    runner = create(:runner, company: @company, created_by: @user)
    args = { project_id: @project.id, workflow_id: @workflow.id }

    refused = with_feature(:external_runners, false, company: @company) do
      call_tool("create_workflow_step", args.merge(name: "Deploy", runner_id: runner.id))
    end
    assert error?(refused)
    assert_match(/External runners are not enabled/, text(refused))

    with_feature(:external_runners, true, company: @company) do
      created = payload(call_tool("create_workflow_step", args.merge(name: "Deploy", runner_id: runner.id)))
      assert_equal runner.id, created["runner_id"]
      step = Step.find(created["id"])

      other = create(:runner, company: @company, created_by: @user)
      payload(call_tool("update_workflow_step", args.merge(step_id: step.id, runner_id: other.id)))
      assert_equal other.id, payload(call_tool("get_workflow_step", args.merge(step_id: step.id)))["runner_id"]

      payload(call_tool("update_workflow_step", args.merge(step_id: step.id, runner_id: nil)))
      assert_nil step.reload.runner_id
    end
  end

  test "workflow step reasoning effort the runtime does not take is refused" do
    [ PersonalTools::CreateWorkflowStep, PersonalTools::UpdateWorkflowStep ].each do |tool|
      effort = tool.tool_definition.input_schema.dig("properties", "reasoning_effort")
      assert_equal %w[string null], effort["type"]
      assert_equal AgentRuntime.reasoning_effort_levels + [ nil ], effort["enum"]
    end

    invalid = call_tool("create_workflow_step",
                        { project_id: @project.id, workflow_id: @workflow.id, name: "Too hard",
                          required_agent_runtime: "gemini_cli", preferred_model: "gemini-3-pro",
                          reasoning_effort: "max" })
    assert error?(invalid)
    assert_match(/Reasoning effort max is not available for gemini_cli/, text(invalid))
  end

  # A level and its model are kept consistent: neither the default model nor a step that
  # leaves its runtime to resolution has anything to check it against.
  test "workflow step reasoning effort without an explicit model or runtime is refused" do
    no_model = call_tool("create_workflow_step",
                         { project_id: @project.id, workflow_id: @workflow.id, name: "Default",
                           required_agent_runtime: "kiro_cli", reasoning_effort: "high" })
    assert error?(no_model)
    assert_match(/Reasoning effort needs an explicitly chosen model/, text(no_model))

    no_runtime = call_tool("create_workflow_step",
                           { project_id: @project.id, workflow_id: @workflow.id, name: "Resolved",
                             preferred_model: "claude-opus-5.5", reasoning_effort: "high" })
    assert error?(no_runtime)
    assert_match(/Reasoning effort needs an explicitly chosen runtime/, text(no_runtime))

    step = Step.find(payload(call_tool("create_workflow_step",
                                       { project_id: @project.id, workflow_id: @workflow.id, name: "Review",
                                         required_agent_runtime: "kiro_cli", preferred_model: "claude-opus-5.5",
                                         reasoning_effort: "high" }))["id"])
    clear_model = call_tool("update_workflow_step",
                            { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id,
                              preferred_model: nil })
    assert error?(clear_model)
    assert_equal [ "claude-opus-5.5", "high" ], [ step.reload.preferred_model, step.reasoning_effort ]
  end

  # Cursor CLI takes a level only on a model the step names, so the model and the
  # level have to be writable through the same tools.
  test "a step's preferred model and reasoning effort are set, changed and cleared together" do
    [ PersonalTools::CreateWorkflowStep, PersonalTools::UpdateWorkflowStep ].each do |tool|
      model = tool.tool_definition.input_schema.dig("properties", "preferred_model")
      assert_equal %w[string null], model["type"]
      assert_equal Step::MODEL_ID_JSON_PATTERN, model["pattern"]
    end

    created = payload(call_tool("create_workflow_step",
                                { project_id: @project.id, workflow_id: @workflow.id, name: "Review",
                                  required_agent_runtime: "claude_code", preferred_model: "claude-opus-5",
                                  reasoning_effort: "high" }))
    assert_equal({ "preferred_model" => "claude-opus-5", "reasoning_effort" => "high" },
                 created.slice("preferred_model", "reasoning_effort"))
    step = Step.find(created["id"])

    updated = payload(call_tool("update_workflow_step",
                                { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id,
                                  preferred_model: "claude-sonnet-5", reasoning_effort: "low" }))
    assert_equal %w[preferred_model reasoning_effort], updated["updated_fields"].sort
    assert_equal [ "claude-sonnet-5", "low" ], [ step.reload.preferred_model, step.reasoning_effort ]

    payload(call_tool("update_workflow_step",
                      { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id,
                        preferred_model: nil, reasoning_effort: nil }))
    assert_equal [ nil, nil ], [ step.reload.preferred_model, step.reasoning_effort ]

    invalid = call_tool("update_workflow_step",
                        { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id,
                          preferred_model: "Not A Model" })
    assert error?(invalid)
  end

  test "duplicate_workflow copies steps and reports what needs manual setup" do
    step = create(:step, workflow: @workflow, name: "S1", instructions: "work")
    create(:sub_step, step: step, name: "check A")

    copy = payload(call_tool("duplicate_workflow",
                             { project_id: @project.id, workflow_id: @workflow.id, name: "Copy of it" }))
    assert_not_equal @workflow.id, copy["id"]
    assert_equal "Copy of it", copy["name"]
    assert_equal @project.id, copy["project_id"]
    assert_equal @workflow.id, copy["source_workflow_id"]
    assert_equal 1, copy["steps_count"]
    assert copy["needs_setup"].any? { |m| m.match?(/not copied/i) }

    duplicated_step = Workflow.find(copy["id"]).steps.not_deleted.first
    assert_equal "S1", duplicated_step.name
    assert_equal [ "check A" ], duplicated_step.sub_steps.active.map(&:name)
  end

  test "duplicate_workflow copies into another reachable project and refuses an unreachable one" do
    create(:step, workflow: @workflow, name: "S1")
    target = create(:project, company: @company, owner: @user)

    copied = payload(call_tool("duplicate_workflow",
                               { project_id: @project.id, workflow_id: @workflow.id,
                                 target_project_id: target.id }))
    assert_equal target.id, copied["project_id"]
    assert_equal target.id, Workflow.find(copied["id"]).scope_id

    outsider = create(:user, :with_company)
    outsider_project = create(:project, company: outsider.companies.first, owner: outsider)
    denied = call_tool("duplicate_workflow",
                       { project_id: @project.id, workflow_id: @workflow.id,
                         target_project_id: outsider_project.id })
    assert error?(denied)
    assert_match(/not found/i, text(denied))
  end

  test "a workflow changes through a draft: edited and test-run by its own id, then applied" do
    create(:agent_credential, user: @user, company: @company)
    mock_workflow_execution_start
    build = create(:step, workflow: @workflow, name: "Build", instructions: "make")
    args = { project_id: @project.id, workflow_id: @workflow.id }

    opened = payload(call_tool("create_workflow_draft", args))
    draft_id = opened["draft_workflow_id"]
    draft_step = opened["draft_steps"].sole
    assert_equal [ true, build.id ], [ opened["created"], draft_step["live_step_id"] ]
    assert_equal draft_id, payload(call_tool("create_workflow_draft", args))["draft_workflow_id"]
    assert_equal draft_id, payload(call_tool("get_workflow", args))["draft_workflow_id"]
    assert_not_includes payload(call_tool("list_workflows", { project_id: @project.id }))["workflows"].pluck("id"), draft_id

    edited = call_tool("update_workflow_step", { project_id: @project.id, workflow_id: draft_id,
                                                 step_id: draft_step["id"], instructions: "make -j8" })
    assert_not error?(edited), text(edited)
    test_run = payload(call_tool("trigger_workflow", { project_id: @project.id, workflow_id: draft_id }))
    assert_equal draft_id, WorkflowRun.find(test_run["run_id"]).workflow_id
    assert_equal "make", build.reload.instructions
    listed = payload(call_tool("list_workflow_runs", { project_id: @project.id }))["runs"].sole
    shown = payload(call_tool("get_workflow_run", { project_id: @project.id, run_id: test_run["run_id"] }))
    assert_equal [ [ true, @workflow.id ] ] * 2,
                 [ listed, shown ].map { |run| run.values_at("draft_test", "draft_of_workflow_id") }

    diff = payload(call_tool("get_workflow_draft_diff", args))
    assert_equal false, diff["live_changed_since_draft"] # rubocop:disable Minitest/RefuteFalse
    assert_equal [ { "change" => "step_changed", "step" => "Build", "step_id" => build.id,
                     "fields" => { "instructions" => { "before" => "make", "after" => "make -j8" } } } ], diff["changes"]
    trigger = call_tool("create_workflow_trigger", { project_id: @project.id, workflow_id: draft_id, kind: "webhook" })
    assert error?(trigger)
    assert_match(/is a draft/, text(trigger))

    applied = payload(call_tool("apply_workflow_draft", { project_id: @project.id, workflow_id: draft_id }))

    assert_equal [ @workflow.reload.current_version_number, true, draft_id ],
                 applied.values_at("current_version_number", "version_created", "closed_draft_workflow_id")
    assert_equal "make -j8", build.reload.instructions
    assert_nil payload(call_tool("get_workflow", args))["draft_workflow_id"]
  end

  test "discard_workflow_draft drops the draft and leaves the live workflow alone" do
    create(:step, workflow: @workflow, name: "Build", instructions: "make")
    args = { project_id: @project.id, workflow_id: @workflow.id }
    draft_id = payload(call_tool("create_workflow_draft", args))["draft_workflow_id"]

    discarded = payload(call_tool("discard_workflow_draft", args))

    assert_equal draft_id, discarded["discarded_draft_workflow_id"]
    assert Workflow.find(draft_id).archived?
    missing = call_tool("get_workflow_draft_diff", args)
    assert error?(missing)
    assert_match(/has no open draft/, text(missing))
  end

  test "list_workflow_runs and get_workflow_run name the board task a run was started for" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board), title: "Fix login")
    for_task = create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: task)
    loose = create(:workflow_run, workflow: @workflow, project: @project, user: @user)

    rows = payload(call_tool("list_workflow_runs", { project_id: @project.id }))["runs"].index_by { |r| r["id"] }
    shown = payload(call_tool("get_workflow_run", { project_id: @project.id, run_id: for_task.id }))

    assert_equal [ task.number, "Fix login" ], rows.fetch(for_task.id).values_at("task_number", "task_title")
    assert_equal [ task.number, "Fix login" ], shown.values_at("task_number", "task_title")
    assert_equal [ nil, nil ], rows.fetch(loose.id).values_at("task_number", "task_title")
  end

  test "list_workflow_runs sums a run's step sessions" do
    step = create(:step, workflow: @workflow, name: "Build", position: 1)
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "failed")
    session = create(:terminal_session, :failed, user: @user, project: @project, session_type: "workflow_step")
    create(:step_run, workflow_run: run, step: step, state: "failed", terminal_session: session)

    row = payload(call_tool("list_workflow_runs", { project_id: @project.id }))["runs"].sole

    assert_equal [ session.agent_type, session.total_tokens, session.cost_cents ],
                 row.values_at("agent_type", "total_tokens", "cost_cents")
  end

  test "trigger_workflow starts a run and list/get_workflow_run report it" do
    run_obj = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "pending")
    WorkflowService.stubs(:start).returns(run_obj)

    body = call_tool("trigger_workflow", { project_id: @project.id, workflow_id: @workflow.id })
    assert_not error?(body)
    assert_equal run_obj.id, payload(body)["run_id"]

    runs = payload(call_tool("list_workflow_runs", { project_id: @project.id }))["runs"]
    assert_includes runs.map { |r| r["id"] }, run_obj.id

    detail = payload(call_tool("get_workflow_run", { project_id: @project.id, run_id: run_obj.id }))
    assert_equal "pending", detail["state"]
  end

  test "trigger_workflow records an MCP launch and starts a repeated idempotency_key only once" do
    create(:agent_credential, user: @user, company: @company)
    mock_workflow_execution_start
    args = { project_id: @project.id, workflow_id: @workflow.id, idempotency_key: "launch-1" }

    first = payload(call_tool("trigger_workflow", args))
    repeat = nil
    assert_no_difference("WorkflowRun.count") { repeat = payload(call_tool("trigger_workflow", args)) }

    assert_equal first["run_id"], repeat["run_id"]
    assert repeat["replayed"]
    detail = payload(call_tool("get_workflow_run", { project_id: @project.id, run_id: first["run_id"] }))
    assert_equal "mcp", detail["source"]
    assert_nil detail["retried_from_run_id"]
  end

  test "trigger_workflow without a mode runs a workflow whose steps all allow it unattended" do
    create(:agent_credential, user: @user, company: @company)
    mock_workflow_execution_start
    create(:step, workflow: @workflow, allow_non_interactive: true)
    create(:step, workflow: @workflow, allow_non_interactive: false, deleted_at: Time.current)

    started = payload(call_tool("trigger_workflow", { project_id: @project.id, workflow_id: @workflow.id }))

    assert_equal "non_interactive", WorkflowRun.find(started["run_id"]).mode
  end

  test "trigger_workflow without a mode waits only on the steps that need a person" do
    create(:agent_credential, user: @user, company: @company)
    mock_workflow_execution_start
    create(:step, workflow: @workflow, allow_non_interactive: true)
    create(:step, workflow: @workflow, allow_non_interactive: false)

    started = payload(call_tool("trigger_workflow", { project_id: @project.id, workflow_id: @workflow.id }))

    assert_equal "mixed", WorkflowRun.find(started["run_id"]).mode
  end

  test "trigger_workflow keeps an interactive mode the caller asks for" do
    create(:agent_credential, user: @user, company: @company)
    mock_workflow_execution_start
    create(:step, workflow: @workflow, allow_non_interactive: true)

    started = payload(call_tool("trigger_workflow",
                                { project_id: @project.id, workflow_id: @workflow.id, mode: "interactive" }))

    assert_equal "interactive", WorkflowRun.find(started["run_id"]).mode
  end

  test "trigger_workflow refuses an idempotency_key already spent on another workflow" do
    create(:agent_credential, user: @user, company: @company)
    mock_workflow_execution_start
    call_tool("trigger_workflow", { project_id: @project.id, workflow_id: @workflow.id, idempotency_key: "launch-1" })
    other = create(:workflow, scope: @project)

    body = nil
    assert_no_difference("WorkflowRun.count") do
      body = call_tool("trigger_workflow", { project_id: @project.id, workflow_id: other.id, idempotency_key: "launch-1" })
    end

    assert error?(body)
    assert_match(/already started run \d+ of another workflow/, text(body))
  end

  test "sub-steps, update, reorder and delete round-trip through workflow authoring tools" do
    s1 = payload(call_tool("create_workflow_step", { project_id: @project.id, workflow_id: @workflow.id, name: "S1" }))
    s2 = payload(call_tool("create_workflow_step", { project_id: @project.id, workflow_id: @workflow.id, name: "S2" }))

    sub = call_tool("create_sub_step",
                    { project_id: @project.id, workflow_id: @workflow.id, step_id: s1["id"], name: "check A" })
    assert_not error?(sub)

    sub_edited = payload(call_tool("update_sub_step",
                                   { project_id: @project.id, workflow_id: @workflow.id, step_id: s1["id"],
                                     sub_step_id: payload(sub)["id"], name: "check A (edited)",
                                     instructions: "do A", required: false }))
    assert_equal "check A (edited)", sub_edited["name"]
    assert_equal [ "name", "instructions", "required" ], sub_edited["updated_fields"]

    read_back = payload(call_tool("get_workflow_step",
                                  { project_id: @project.id, workflow_id: @workflow.id, step_id: s1["id"] }))
    assert_equal [ { "id" => payload(sub)["id"], "name" => "check A (edited)", "position" => 1,
                     "required" => false, "instructions" => "do A" } ], read_back["sub_steps"]

    dropped = payload(call_tool("delete_sub_step",
                                { project_id: @project.id, workflow_id: @workflow.id, step_id: s1["id"],
                                  sub_step_id: payload(sub)["id"] }))
    assert dropped["soft_deleted"]
    assert SubStep.find(payload(sub)["id"]).deleted?

    upd = call_tool("update_workflow_step",
                    { project_id: @project.id, workflow_id: @workflow.id, step_id: s2["id"],
                      depends_on_step_ids: [ s1["id"] ] })
    assert_not error?(upd)

    reordered = call_tool("reorder_workflow_steps",
                          { project_id: @project.id, workflow_id: @workflow.id, step_ids: [ s2["id"], s1["id"] ] })
    assert_not error?(reordered)

    # s1 has a dependent (s2) → delete rejected
    blocked = call_tool("delete_workflow_step", { project_id: @project.id, workflow_id: @workflow.id, step_id: s1["id"] })
    assert error?(blocked)
    assert_match(/depend on it/i, blocked.dig("result", "content").map { |c| c["text"] }.join(" "))

    ok = call_tool("delete_workflow_step", { project_id: @project.id, workflow_id: @workflow.id, step_id: s2["id"] })
    assert_not error?(ok)
  end

  test "reorder_sub_steps rewrites positions and rejects a partial id list" do
    step = @workflow.steps.create!(name: "S", position: 1)
    a = create(:sub_step, step: step, name: "A", position: 1)
    b = create(:sub_step, step: step, name: "B", position: 2)

    partial = call_tool("reorder_sub_steps", { project_id: @project.id, workflow_id: @workflow.id,
                                               step_id: step.id, sub_step_ids: [ b.id ] })
    assert error?(partial)
    assert_match(/missing sub-step ids/i, text(partial))

    ok = payload(call_tool("reorder_sub_steps", { project_id: @project.id, workflow_id: @workflow.id,
                                                  step_id: step.id, sub_step_ids: [ b.id, a.id ] }))
    assert_equal [ b.id, a.id ], ok["new_order"]

    read_back = payload(call_tool("get_workflow_step",
                                  { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id }))
    assert_equal %w[B A], read_back["sub_steps"].map { |ss| ss["name"] }
  end

  test "delete_sub_step soft-deletes a sub-step that already ran, keeping run history" do
    step = @workflow.steps.create!(name: "S", position: 1)
    sub = create(:sub_step, step: step)
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    ssr = create(:sub_step_run, sub_step: sub, step_run: create(:step_run, workflow_run: run, step: step, state: "running"))

    body = payload(call_tool("delete_sub_step",
                             { project_id: @project.id, workflow_id: @workflow.id,
                               step_id: step.id, sub_step_id: sub.id }))
    assert body["soft_deleted"]
    assert sub.reload.deleted?
    assert SubStepRun.exists?(ssr.id)

    read_back = payload(call_tool("get_workflow_step",
                                  { project_id: @project.id, workflow_id: @workflow.id, step_id: step.id }))
    assert_empty read_back["sub_steps"]
  end

  test "sub-step authoring tools reject a sub_step_id from another step" do
    mine = @workflow.steps.create!(name: "Mine", position: 1)
    other = @workflow.steps.create!(name: "Other", position: 2)
    foreign = create(:sub_step, step: other)

    %w[update_sub_step delete_sub_step].each do |tool|
      body = call_tool(tool, { project_id: @project.id, workflow_id: @workflow.id,
                               step_id: mine.id, sub_step_id: foreign.id, name: "hijacked" })
      assert error?(body), "#{tool} accepted a foreign sub_step_id"
      assert_match(/not found/i, text(body))
    end
    assert_not_equal "hijacked", foreign.reload.name
    assert_not foreign.deleted?
  end

  test "update_sub_step with no updatable field is an error" do
    step = @workflow.steps.create!(name: "S", position: 1)
    sub = create(:sub_step, step: step)

    body = call_tool("update_sub_step", { project_id: @project.id, workflow_id: @workflow.id,
                                          step_id: step.id, sub_step_id: sub.id })
    assert error?(body)
    assert_match(/no fields to update/i, text(body))
  end

  test "cancel_workflow_run delegates to WorkflowService.cancel" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    WorkflowService.expects(:cancel).with(run: run, by: @user)

    body = call_tool("cancel_workflow_run", { project_id: @project.id, run_id: run.id })
    assert_not error?(body)
  end

  test "skip_step_run skips the running step, not a later one the run has not reached" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    created_at = 1.minute.ago
    running = create(:step_run, :running, workflow_run: run, step: @workflow.steps.create!(name: "A", position: 1),
                                          created_at: created_at)
    later = create(:step_run, workflow_run: run, step: @workflow.steps.create!(name: "B", position: 2),
                              created_at: created_at + 1.second)
    TemporalService.stubs(:send_signal).returns({ ok: true })

    skipped = payload(call_tool("skip_step_run", { project_id: @project.id, run_id: run.id, reason: "n/a" }))

    assert_equal running.id, skipped["skipped_step_run_id"]
    assert_equal %w[skipped pending], [ running.reload.state, later.reload.state ]
  end

  test "skip_step_run picks no step among parallel ones unless step_run_id names it" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    a = create(:step_run, :running, workflow_run: run, step: @workflow.steps.create!(name: "A", position: 1))
    b = create(:step_run, :running, workflow_run: run, step: @workflow.steps.create!(name: "B", position: 2))
    TemporalService.stubs(:send_signal).returns({ ok: true })

    assert error?(call_tool("skip_step_run", { project_id: @project.id, run_id: run.id }))
    assert_not error?(call_tool("skip_step_run", { project_id: @project.id, run_id: run.id, step_run_id: b.id }))
    assert_equal %w[running skipped], [ a.reload.state, b.reload.state ]
  end

  test "retry_step_run starts the failed step again on its open run" do
    TemporalService.stubs(:workflow_open?).returns(true)
    TemporalService.stubs(:send_signal).returns({ ok: true })
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step = @workflow.steps.create!(name: "S", position: 1)
    failed = create(:step_run, workflow_run: run, step: step, state: "failed")
    create(:step_run, workflow_run: run, step: @workflow.steps.create!(name: "Next", position: 2))

    retried = payload(call_tool("retry_step_run", { project_id: @project.id, run_id: run.id }))

    assert_equal [ run.id, failed.id ], retried.values_at("run_id", "retried_step_run_id")
    assert_equal %w[failed pending], run.step_runs.where(step: step).order(:id).pluck(:state)
  end

  test "list_agents lists project agents" do
    agent = create(:agent, scope: @project, title: "Reviewer")

    rows = payload(call_tool("list_agents", { project_id: @project.id }))["agents"]

    assert_equal [ { "id" => agent.id, "name" => agent.name, "title" => "Reviewer", "scope" => "Project" } ], rows
  end

  test "validate_workflow reports what must be fixed and what is worth a look" do
    create(:step, workflow: @workflow, name: "Draft it", instructions: nil)

    report = payload(call_tool("validate_workflow", { project_id: @project.id, workflow_id: @workflow.id }))

    assert_equal [ @workflow.id, false, 1 ], report.values_at("workflow_id", "valid", "steps_count")
    assert_includes report["errors"], "Step 'Draft it' has no instructions"
    assert_includes report["warnings"], "Step 'Draft it' has no agent — it runs with the default persona"
  end

  test "delete_workflow soft-deletes and cannot cross into another project" do
    other = create(:user, :with_company)
    other_project = create(:project, company: other.companies.first, owner: other)
    other_wf = create(:workflow, scope: other_project)

    denied = call_tool("delete_workflow", { project_id: @project.id, workflow_id: other_wf.id })
    assert error?(denied)
    assert_match(/not found/i, denied.dig("result", "content").first["text"])

    ok = call_tool("delete_workflow", { project_id: @project.id, workflow_id: @workflow.id })
    assert_not error?(ok)
    assert @workflow.reload.deleted_at.present?
  end

  test "a read-only viewer can list but not create workflows" do
    viewer = create(:user, :viewer, company: @company)
    @project.add_collaborator(viewer)
    vtoken = viewer.regenerate_mcp_token!

    assert_not error?(call_tool("list_workflows", { project_id: @project.id }, token: vtoken))

    write = call_tool("create_workflow", { project_id: @project.id, name: "nope" }, token: vtoken)
    assert error?(write)
    assert_match(/not allowed/i, write.dig("result", "content").first["text"])
  end
end
