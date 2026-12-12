# frozen_string_literal: true

require "test_helper"

# Personal MCP: runner management (docs/design/agent-runtimes/runner-mcp-tools.md). The tools
# follow the runners pages: the same policies, feature gate and validations.
class PersonalMCPRunnersTest < ActionDispatch::IntegrationTest
  RUNNER_TOOLS = %w[
    list_runner_types list_runners get_runner list_runner_environments create_runner update_runner
    disable_runner enable_runner check_runner add_runner_machine revoke_runner delete_runner
    revoke_runner_environment
  ].freeze
  DESTRUCTIVE = %w[revoke_runner delete_runner revoke_runner_environment].freeze

  setup do
    @company = create(:company)
    @admin = create(:user, :admin, company: @company)
    @owner = create(:user, :employee, company: @company)
    @project = create(:project, company: @company, owner: @owner)
    @collaborator = create(:user, :employee, company: @company)
    @project.add_collaborator(@collaborator)
    FeatureFlag.find_or_create_by!(key: "external_runners").overrides.create!(company: @company, enabled: true, reason: "test")
    @own = create(:runner, company: @company, project: @project, created_by: @owner, name: "Project box")
    @shared = create(:runner, company: @company, created_by: @admin, name: "Company box")
    @admin_token = @admin.regenerate_mcp_token!
    @owner_token = @owner.regenerate_mcp_token!
    @collaborator_token = @collaborator.regenerate_mcp_token!
  end

  def call_tool(name, args = {}, token: @admin_token)
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{token}" }
    response.parsed_body
  end

  def payload(body) = JSON.parse(body.dig("result", "content").first["text"])
  def error?(body) = body.dig("result", "isError")
  def text(body) = body.dig("result", "content").map { |c| c["text"] }.join(" ")
  def in_project(**args) = { project_id: @project.id, **args }
  def in_company(**args) = { company_id: @company.id, **args }

  # -- Reads ---------------------------------------------------------------------------

  test "a project member lists the project's runners and the company's, and sees they cannot manage the company's" do
    other = create(:runner, :project_runner, company: @company, created_by: @admin)

    body = call_tool("list_runners", in_project, token: @collaborator_token)

    assert_not error?(body), text(body)
    runners = payload(body)["runners"].index_by { |runner| runner["id"] }
    assert_equal [ @own.id, @shared.id ].sort, runners.keys.sort
    assert_not runners.key?(other.id)
    assert_equal [ "project", "company" ], [ runners[@own.id]["scope"], runners[@shared.id]["scope"] ]
    assert runners.values.none? { |runner| runner["can_manage"] }
  end

  test "the project owner manages the project's runner and not the company's" do
    runners = payload(call_tool("list_runners", in_project, token: @owner_token))["runners"].index_by { |runner| runner["id"] }

    assert runners[@own.id]["can_manage"]
    assert_not runners[@shared.id]["can_manage"]
  end

  test "a company call lists the company's own runners only" do
    body = call_tool("list_runners", in_company)

    assert_equal [ @shared.id ], payload(body)["runners"].pluck("id")
  end

  test "get_runner returns the config, limits, health and the integration of a coder runner" do
    coder = create(:runner, :coder, company: @company, created_by: @admin, health: { "checked_at" => "now" })

    body = payload(call_tool("get_runner", in_company(runner_id: coder.id)))

    assert_equal "coder", body["runner_type"]
    assert_equal({ "checked_at" => "now" }, body["health"])
    assert_equal coder.integration.id, body.dig("integration", "id")
    assert_equal [ "reuse_policy", "fresh" ], [ "reuse_policy", body["reuse_policy"] ]
    assert body.key?("max_concurrency") && body.key?("max_environments") && body.key?("last_seen_at")
    assert_not_includes body.to_json, "_preserve"
  end

  test "list_runner_environments returns machines of a manual runner and environments of a coder runner" do
    # The adapters preload for runs that hold a session; this one has none.
    Bullet.enable = false
    machine = create(:runner_environment, runner: @shared, auto_update: false, facts: { "docker" => "27.1.0" })
    coder = create(:runner, :coder, company: @company, created_by: @admin)
    environment = create(:runner_environment, :allocated, runner: coder, company: @company)

    machines = payload(call_tool("list_runner_environments", in_company(runner_id: @shared.id)))
    environments = payload(call_tool("list_runner_environments", in_company(runner_id: coder.id)))

    assert_equal "machines", machines["kind"]
    assert_equal [ machine.id, false ], [ machines["items"].sole["id"], machines["items"].sole["auto_update"] ]
    assert_not machines["items"].sole.key?("facts"), "the runner page's machine list has no facts, nor has the tool"
    assert_equal "environments", environments["kind"]
    assert_equal [ environment.id, "provisioning" ], [ environments["items"].sole["id"], environments["items"].sole["state"] ]
  ensure
    Bullet.enable = true
  end

  test "list_runner_types returns plain data with each type's schema" do
    types = payload(call_tool("list_runner_types", token: @collaborator_token))["runner_types"]

    manual = types.find { |type| type["runner_type"] == "manual" }
    assert_kind_of Hash, manual["config_schema"]
    assert_equal Runners::Interface.type_catalog.pluck(:runner_type).map(&:to_s), types.pluck("runner_type")
  end

  # -- Writes ---------------------------------------------------------------------------

  test "an admin creates, updates, disables, enables and deletes a company runner" do
    created = call_tool("create_runner", in_company(name: "Farm", runner_type: "manual", max_concurrency: 2))
    assert_not error?(created), text(created)
    id = payload(created)["id"]
    runner = Runner.find(id)
    assert_equal [ nil, @admin.id, 2 ], [ runner.project_id, runner.created_by_id, runner.max_concurrency ]

    updated = call_tool("update_runner", in_company(runner_id: id, name: "Farm 2", max_concurrency: 3))
    assert_not error?(updated), text(updated)
    assert_equal [ "Farm 2", 3 ], runner.reload.values_at(:name, :max_concurrency)

    assert_not error?(call_tool("disable_runner", in_company(runner_id: id)))
    assert_equal "disabled", runner.reload.status
    assert_not error?(call_tool("enable_runner", in_company(runner_id: id)))
    assert_equal "pending", runner.reload.status

    deleted = call_tool("delete_runner", in_company(runner_id: id))
    assert_not error?(deleted), text(deleted)
    assert runner.reload.deleted?
    assert_equal "revoked", runner.status
  end

  test "the project owner creates a project runner" do
    body = call_tool("create_runner", in_project(name: "Mine", runner_type: "manual", max_concurrency: 1), token: @owner_token)

    assert_not error?(body), text(body)
    runner = Runner.find(payload(body)["id"])
    assert_equal [ @project.id, @company.id ], [ runner.project_id, runner.company_id ]
  end

  test "revoke_runner revokes, and a second revoke is refused with the page's sentence" do
    assert_not error?(call_tool("revoke_runner", in_company(runner_id: @shared.id)))
    assert_equal "revoked", @shared.reload.status

    again = call_tool("revoke_runner", in_company(runner_id: @shared.id))
    assert error?(again)
    assert_includes text(again), "A revoked runner cannot be revoked"
    assert_includes text(call_tool("enable_runner", in_company(runner_id: @shared.id))), "A revoked runner cannot be enabled"
  end

  test "revoke_runner_environment ends the machine and the session it held" do
    machine = create(:runner_environment, runner: @shared)

    body = call_tool("revoke_runner_environment", in_company(runner_id: @shared.id, environment_id: machine.id))

    assert_not error?(body), text(body)
    assert machine.reload.gone?
    again = call_tool("revoke_runner_environment", in_company(runner_id: @shared.id, environment_id: machine.id))
    assert_match(/already gone/, text(again))
  end

  test "check_runner runs the check, and refuses a disabled runner" do
    Runners::Interface.expects(:check_runner!).with { |runner| runner.id == @shared.id }.returns(false)

    body = payload(call_tool("check_runner", in_company(runner_id: @shared.id)))
    assert_equal [ @shared.id, false ], [ body["runner_id"], body["changed"] ]

    @shared.disable!
    refused = call_tool("check_runner", in_company(runner_id: @shared.id))
    assert error?(refused)
    assert_includes text(refused), "A disabled runner cannot be checked"
  end

  # -- Required cases: who is refused, and what is out of reach --------------------------

  test "a user without the right to manage runners is refused every write" do
    writes = {
      "create_runner" => { name: "X", runner_type: "manual", max_concurrency: 1 }, "update_runner" => { name: "X" },
      "disable_runner" => {}, "enable_runner" => {}, "check_runner" => {}, "add_runner_machine" => {},
      "revoke_runner" => {}, "delete_runner" => {}, "revoke_runner_environment" => { environment_id: 0 }
    }
    machine = create(:runner_environment, runner: @own)

    {
      "a collaborator of the project" => [ @collaborator_token, in_project ],
      "a company member who is not an admin" => [ @collaborator_token, in_company ]
    }.each do |who, (token, scope)|
      target = scope.key?(:project_id) ? @own : @shared
      writes.each do |tool, extra|
        arguments = scope.merge(extra).merge(tool == "create_runner" ? {} : { runner_id: target.id })
        arguments[:environment_id] = machine.id if tool == "revoke_runner_environment"
        body = call_tool(tool, arguments, token: token)

        assert error?(body), "#{who} was not refused by #{tool}"
        assert_match(/Not allowed/, text(body), "#{who}, #{tool}")
      end
    end
    assert_equal [ "pending", "pending" ], [ @own.reload.status, @shared.reload.status ]
    assert_not @own.deleted?
    assert_empty Runner.where(name: "X")
  end

  test "a runner of another project, or of another company, is not found by any tool" do
    other_project = create(:project, company: @company, owner: @owner)
    elsewhere = create(:runner, company: @company, project: other_project, created_by: @admin)
    stranger_company = create(:company)
    foreign = create(:runner, company: stranger_company, created_by: create(:user, :admin, company: stranger_company))
    foreign_machine = create(:runner_environment, runner: foreign)

    [ elsewhere, foreign ].each do |runner|
      [ in_project, in_company ].each do |scope|
        (RUNNER_TOOLS - %w[list_runner_types list_runners create_runner]).each do |tool|
          arguments = scope.merge(runner_id: runner.id)
          arguments[:environment_id] = 0 if tool == "revoke_runner_environment"
          body = call_tool(tool, arguments)

          assert error?(body), "#{tool} reached runner #{runner.id}"
          assert_match(/not found|not an active member/i, text(body), "#{tool}, #{scope.keys.first}")
        end
      end
    end
    assert_equal "pending", elsewhere.reload.status
    assert_equal "pending", foreign.reload.status
    assert_not foreign_machine.reload.gone?
    assert_not payload(call_tool("list_runners", in_project))["runners"].pluck("id").include?(elsewhere.id)
    assert_match(/not an active member/, text(call_tool("list_runners", { company_id: stranger_company.id })))
  end

  test "a company runner is found by a read with project_id, and not found by a write" do
    assert_not error?(call_tool("get_runner", in_project(runner_id: @shared.id)))

    %w[update_runner disable_runner revoke_runner delete_runner check_runner add_runner_machine].each do |tool|
      body = call_tool(tool, in_project(runner_id: @shared.id, name: "Hijacked"))

      assert error?(body), tool
      assert_match(/not found in this project; a company runner is managed with company_id/, text(body), tool)
    end
    assert_equal "Company box", @shared.reload.name
  end

  test "exactly one of project_id and company_id is required" do
    both = call_tool("list_runners", { project_id: @project.id, company_id: @company.id })
    neither = call_tool("list_runners", {})

    [ both, neither ].each do |body|
      assert error?(body)
      assert_match(/exactly one of project_id and company_id/, text(body))
    end
    assert error?(call_tool("create_runner", { name: "X", runner_type: "manual" }))
    assert_empty Runner.where(name: "X")
  end

  # -- The same rules as the UI ---------------------------------------------------------

  test "every runner tool refuses a company without external_runners" do
    FeatureFlagOverride.where(company: @company).delete_all

    (RUNNER_TOOLS - %w[list_runner_types]).each do |tool|
      body = call_tool(tool, in_company(runner_id: @shared.id, name: "X", runner_type: "manual", max_concurrency: 1, environment_id: 0))

      assert error?(body), tool
      assert_match(/External runners are not enabled/, text(body), tool)
    end
    assert_equal "Company box", @shared.reload.name
  end

  test "update_runner refuses the type and the integration" do
    %i[runner_type integration_id].each do |key|
      body = call_tool("update_runner", in_company(runner_id: @shared.id, key => "coder"))

      assert error?(body)
      assert_match(/#{key} cannot be changed after the runner is created/, text(body))
    end
    assert_equal "manual", @shared.reload.runner_type
  end

  test "update_runner refuses a changed execution_mode with execution_mode_locked" do
    runner = create(:runner, :coder, company: @company, created_by: @admin, name: "Cloud box")

    body = call_tool("update_runner", in_company(runner_id: runner.id, config: { "execution_mode" => "host" }))

    assert error?(body)
    assert_match(/execution_mode_locked/, text(body))
    assert_equal({}, runner.reload.config.to_h)
  end

  test "create_runner refuses another company's integration" do
    foreign = create(:integration, :coder, company: create(:company))

    body = call_tool("create_runner", in_company(name: "Cloud", runner_type: "coder", max_concurrency: 1, integration_id: foreign.id))

    assert error?(body)
    assert_match(/not found/, text(body))
    assert_empty Runner.where(name: "Cloud")
  end

  test "the model's validations answer: a taken name, a refused config key, a privileged mount without the opt-in" do
    taken = call_tool("create_runner", in_company(name: "company box", runner_type: "manual", max_concurrency: 1))
    unknown = call_tool("update_runner", in_company(runner_id: @shared.id, config: { "no_such_key" => 1 }))
    socket = call_tool("update_runner", in_company(runner_id: @shared.id, config: { "container" => { "docker_socket" => true } }))
    policy = call_tool("update_runner", in_company(runner_id: @shared.id, reuse_policy: "fresh"))

    [ taken, unknown, socket, policy ].each { |body| assert error?(body) }
    assert_match(/Name has already been taken/, text(taken))
    assert_match(/Config/, text(unknown))
    assert_match(/Config/, text(socket))
    assert_match(/Reuse policy/, text(policy))
    assert_equal({}, @shared.reload.config.to_h)
  end

  test "add_runner_machine returns the runner's page and never a token" do
    body = call_tool("add_runner_machine", in_company(runner_id: @shared.id))

    assert_not error?(body), text(body)
    assert_includes payload(body)["runner_url"], "/settings/runners/#{@shared.id}"
    assert_not_includes text(body).downcase, "token\":"
    assert_empty RunnerCredential.all

    project = payload(call_tool("add_runner_machine", in_project(runner_id: @own.id), token: @owner_token))
    assert_includes project["runner_url"], "/projects/#{@project.id}/runners/#{@own.id}"
  end

  test "add_runner_machine is refused for a coder runner and a revoked runner" do
    coder = create(:runner, :coder, company: @company, created_by: @admin)
    Runners::Interface.revoke_runner!(@shared)

    assert_match(/Only a manual runner/, text(call_tool("add_runner_machine", in_company(runner_id: coder.id))))
    assert_match(/revoked runner takes no machine/, text(call_tool("add_runner_machine", in_company(runner_id: @shared.id))))
    assert_empty RunnerCredential.where(kind: "registration")
  end

  # -- The server ---------------------------------------------------------------------

  test "the three destructive tools carry destructiveHint and the others do not" do
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
                 headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                            "Authorization" => "Bearer #{@admin_token}" }
    tools = response.parsed_body.dig("result", "tools").index_by { |tool| tool["name"] }

    assert_equal RUNNER_TOOLS.sort, tools.keys.grep(/runner/).sort & RUNNER_TOOLS.sort
    DESTRUCTIVE.each { |name| assert tools.fetch(name).dig("annotations", "destructiveHint"), name }
    read_only = %w[list_runner_types list_runners get_runner list_runner_environments add_runner_machine]
    read_only.each { |name| assert tools.fetch(name).dig("annotations", "readOnlyHint"), name }
    (RUNNER_TOOLS - DESTRUCTIVE - read_only).each { |name| assert_nil tools.fetch(name)["annotations"], name }
  end

  test "the Aixle Builder is served none of the runner tools, and the catalog groups them under Runners" do
    assert_empty Tools::BuilderToolset.definitions.map(&:name) & RUNNER_TOOLS

    defs = Tools::Registry.for_audience(:user).select { |definition| RUNNER_TOOLS.include?(definition.name) }
    assert_equal RUNNER_TOOLS.sort, defs.map(&:name).sort
    assert(defs.all? { |definition| definition.tags.include?(:runners) })
    (DESTRUCTIVE - %w[delete_runner]).each { |name| assert_includes Tools::PersonalMCPGuides::INSTRUCTIONS, "`#{name}`" }
  end
end
