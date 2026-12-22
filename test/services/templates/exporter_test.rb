# frozen_string_literal: true

require "test_helper"

class Templates::ExporterTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    create(:tool, :system, name: "board_add_comment")
    package = Templates::Package.from_directory(Rails.root.join("test/fixtures/files/templates/dev-team-sdlc"))
    @source = install(package, secrets: { "SENTRY_TOKEN" => "tok-1" }).project
  end

  def install(package, key: SecureRandom.hex(4), **options)
    template = CatalogTemplate.new.assign_package(package, commit_sha: SecureRandom.hex(20)).tap(&:save!)
    Templates::Installer.new(catalog_template: template, user: @user, target: { company: @company },
                             idempotency_key: key, **options).apply
  end

  def export(project = @source, **options)
    Templates::Exporter.new(project: project, namespace: "acme", slug: "exported", name: "Exported", include_assets: true, **options).call
  end

  test "an installed template exports to a valid package that installs again the same way" do
    result = export

    definition = result.package.definition
    assert_equal "project", result.package.kind
    assert_equal({ "name" => "SENTRY_ORG", "value" => "acme" }, definition["variables"].find { |v| v["name"] == "SENTRY_ORG" })
    assert_equal [ "SENTRY_TOKEN" ], definition.dig("requires", "secrets").pluck("name")
    assert_not_includes result.template_yaml, "tok-1"
    registry = definition["skills"].find { |s| s["registry"] }
    assert_equal "acme/skills@code-review", registry["registry"]
    assert_equal "app.linear/linear", definition["mcp_servers"].find { |s| s["connector"] }.dig("connector", "name")
    assert_equal [ "platform" ], definition["tools"].select { |t| t["platform"] }.map { |t| t.keys - [ "key" ] }.flatten.uniq
    assert_equal %w[column schedule], definition["triggers"].pluck("kind")
    assert_equal "manual", definition["triggers"].first["trigger_mode"], "exports what the project runs now"

    copy = install(result.package).project
    assert_equal @source.boards.sole.board_columns.pluck(:name), copy.boards.sole.board_columns.pluck(:name)
    assert_equal @source.workflows.sole.steps.order(:position).pluck(:name, :instructions),
                 copy.workflows.sole.steps.order(:position).pluck(:name, :instructions)
    assert_equal @source.agents.pluck(:name, :persona), copy.agents.pluck(:name, :persona)
  end

  test "a schedule that skips while running exports that and installs the same way" do
    schedule = @source.workflows.sole.trigger_bindings.sole
    schedule.update!(schedule_config: schedule.schedule_config.merge("skip_while_running" => true))

    result = export

    assert_equal true, result.package.definition["triggers"].find { |t| t["kind"] == "schedule" }["skip_while_running"] # rubocop:disable Minitest/AssertTruthy
    assert install(result.package).project.workflows.sole.trigger_bindings.sole.skip_while_running?
  end

  test "an email trigger travels without its address or list, and the install gets an address of its own" do
    workflow = @source.workflows.sole
    workflow.steps.update_all(allow_non_interactive: true)
    inbox = create(:email_inbox, project: @source, sender_policy: "list", allowed_senders: [ "ada@example.com" ])
    create(:trigger_binding, project: @source, workflow: workflow, created_by: @user, name: "Intake",
                             event_type: "email.received", email_inbox: inbox)

    result = export
    exported = result.package.definition["triggers"].find { |t| t["kind"] == "email" }
    copy = install(result.package).project

    assert_equal "members", exported["sender_policy"]
    assert_not_includes result.template_yaml, inbox.local_part
    assert_not_includes result.template_yaml, "ada@example.com"
    copied = copy.email_inboxes.sole
    assert_equal [ "members", false ], [ copied.sender_policy, TriggerBinding.find_by!(email_inbox: copied).enabled ]
    assert_not_equal inbox.local_part, copied.local_part
  end

  test "references travel as package keys and come back as the copy's ids" do
    workflow = @source.workflows.sole
    first, second = workflow.steps.order(:position).to_a.first(2)
    sentry = @source.mcp_servers.find_by!(name: "Sentry")
    skill = @source.skills.find_by!(name: "house-style")
    org = @source.config_items.find_by!(name: "SENTRY_ORG")
    board_tool = Tool.find_by!(name: "board_add_comment")
    first.update!(output_asset_specs: [ { "name" => "triage.md" } ])
    second.update!(mcp_server_ids: second.mcp_server_ids | [ sentry.id ], depends_on_step_ids: [ first.id ],
                   skill_ids: second.skill_ids | [ skill.id ], config_item_ids: second.config_item_ids | [ org.id ],
                   tool_ids: second.tool_ids | [ board_tool.id ],
                   instructions: "Read {{output:#{first.id}:triage.md}} from {{step:#{first.id}}}; ask {{mcp:#{sentry.id}}}. " \
                                 "Use {{skill:#{skill.id}}}, {{tool:#{board_tool.id}}} and {{config_item:#{org.id}}}.")

    result = export
    exported = result.package.definition["workflows"].sole["steps"].find { |step| step["name"] == second.name }

    assert_match(/\ARead \{\{output:[a-z][a-z0-9_]*:triage\.md\}\} from \{\{step:[a-z][a-z0-9_]*\}\}; ask \{\{mcp:[a-z][a-z0-9_]*\}\}\. /,
                 exported["instructions"])
    assert_match(/Use \{\{skill:house_style\}\}, \{\{tool:board_add_comment\}\} and \{\{config_item:SENTRY_ORG\}\}\.\z/,
                 exported["instructions"])

    copy = install(result.package).project
    copy_first, copy_second = copy.workflows.sole.steps.order(:position).to_a.first(2)
    copy_sentry = copy.mcp_servers.find_by!(name: "Sentry")
    copy_skill = copy.skills.find_by!(name: "house-style")
    copy_org = copy.config_items.find_by!(name: "SENTRY_ORG")
    assert_equal "Read {{output:#{copy_first.id}:triage.md}} from {{step:#{copy_first.id}}}; ask {{mcp:#{copy_sentry.id}}}. " \
                 "Use {{skill:#{copy_skill.id}}}, {{tool:#{board_tool.id}}} and {{config_item:#{copy_org.id}}}.",
                 copy_second.instructions
  end

  test "a skill's extra files travel with it" do
    skill = @source.skills.find_by!(name: "house-style")
    skill.update!(files: skill.files.merge("examples/good.rb" => "def small = 1\n"))

    result = export
    entry = result.package.section("skills").find { |s| s["path"] }

    assert_equal [ "examples/good.rb" ], entry["files"].pluck("path")
    copy = install(result.package).project.skills.find_by!(name: "house-style")
    assert_equal "def small = 1\n", copy.files["examples/good.rb"]
  end

  test "a literal MCP header value aborts the export and names the server" do
    @source.mcp_servers.find_by!(name: "Sentry").update!(headers: { "Authorization" => "Bearer sk-live-123" })

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert_match(/MCP server Sentry: Authorization holds a literal value/, error.message)
  end

  test "a stdio server written before packages had to be pinned aborts the export and names the fix" do
    files = create(:mcp_server, :stdio_transport, name: "Files", scope: @source, command: "npx", args: [ "@acme/files-mcp@1.4.0" ])
    files.update_columns(args: [ "@acme/files-mcp" ])
    step = @source.workflows.sole.steps.order(:position).first
    step.update!(mcp_server_ids: step.mcp_server_ids | [ files.id ])

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert_match(%r{mcp server Files command: must pin @acme/files-mcp to an exact version}, error.message)
  end

  test "an image that is not pinned by digest aborts the export" do
    @source.tools.find_by!(name: "run_tests").update!(docker_image: "ghcr.io/acme/runner:latest")

    error = assert_raises(Templates::Exporter::ExportError) { export }
    assert_match(/not pinned by digest/, error.message)
  end

  test "a Kiro step with a reasoning effort exports to a valid package and installs with it" do
    step = @source.workflows.sole.steps.order(:position).first
    step.update!(required_agent_runtime: "kiro_cli", preferred_model: "claude-opus-5.5", reasoning_effort: "high")

    result = export

    exported = result.package.definition["workflows"].first["steps"].first
    assert_equal %w[kiro_cli claude-opus-5.5 high],
                 exported.values_at("required_agent_runtime", "preferred_model", "reasoning_effort")
    copied = install(result.package).project.workflows.sole.steps.order(:position).first
    assert_equal %w[kiro_cli claude-opus-5.5 high],
                 [ copied.required_agent_runtime, copied.preferred_model, copied.reasoning_effort ]
  end

  test "a step that runs in the terminal exports to a valid package and installs so" do
    @source.workflows.sole.steps.order(:position).first.update!(interface: "terminal")

    result = export

    assert_equal "terminal", result.package.definition["workflows"].first["steps"].first["interface"]
    assert_equal "terminal", install(result.package).project.workflows.sole.steps.order(:position).first.interface
  end

  test "inherit_all_project_resources is flattened into explicit lists" do
    workflow = @source.workflows.sole
    workflow.update!(config: workflow.config.merge("inherit_all_project_resources" => true))

    result = export

    base = result.package.definition["workflows"].first["base"]
    assert_equal @source.mcp_servers.count, base["mcp_servers"].size
    assert(result.notes.any? { |note| note.include?("inherited every project resource") })
  end

  test "AWS roles are left out of the package, which installs with none" do
    workflow = @source.workflows.sole
    role = create(:aws_oidc_role, name: "prod-diag", role_arn: "arn:aws:iam::210987654321:role/prod-diag",
                                  integration: create(:integration, :cloud_access, company: @company, project: @source))
    workflow.steps.order(:position).first.update!(aws_oidc_role_ids: [ role.id ])
    workflow.merge_config!("base_aws_oidc_role_ids" => [ role.id ])

    result = export

    assert_not_includes result.template_yaml, "prod-diag"
    assert_not_includes result.template_yaml, "210987654321"
    assert_match(/uses AWS roles, which are not exported/, result.notes.join)
    copy = install(result.package).project.workflows.sole
    assert_empty copy.base_aws_oidc_role_ids
    assert(copy.steps.all? { |step| step.aws_oidc_role_ids.empty? })
  end

  test "Google roles are left out of the package, which installs with none" do
    workflow = @source.workflows.sole
    role = create(:google_role, name: "reports", service_account_email: "reports-agent@acme-flow.iam.gserviceaccount.com",
                                integration: create(:integration, :cloud_access, company: @company, project: @source))
    workflow.steps.order(:position).first.update!(google_role_ids: [ role.id ])
    workflow.merge_config!("base_google_role_ids" => [ role.id ])

    result = export

    assert_not_includes result.template_yaml, "reports-agent"
    assert_match(/uses Google roles, which are not exported/, result.notes.join)
    copy = install(result.package).project.workflows.sole
    assert_empty copy.base_google_role_ids
    assert(copy.steps.all? { |step| step.google_role_ids.empty? })
  end

  test "Azure roles are left out of the package, which installs with none" do
    workflow = @source.workflows.sole
    role = create(:azure_role, name: "ops", client_id: "6f1e2d3c-4b5a-4968-8776-5a4b3c2d1e0f",
                               integration: create(:integration, :cloud_access, company: @company, project: @source))
    workflow.steps.order(:position).first.update!(azure_role_ids: [ role.id ])
    workflow.merge_config!("base_azure_role_ids" => [ role.id ])

    result = export

    assert_not_includes result.template_yaml, role.client_id
    assert_match(/uses Azure roles, which are not exported/, result.notes.join)
    copy = install(result.package).project.workflows.sole
    assert_empty copy.base_azure_role_ids
    assert(copy.steps.all? { |step| step.azure_role_ids.empty? })
  end

  test "a single agent exports on its own as an agent template" do
    agent = @source.agents.find_by!(name: "architect")

    result = export(workflow_ids: [], agent_ids: [ agent.id ], include_board: false, include_assets: false)

    assert_equal "agent", result.package.kind
    assert_equal [ "architect" ], result.package.section("agents").pluck("name")
    assert_empty result.package.section("workflows")
  end

  test "a tool, a server, a file or a variable exports on its own, with what it needs" do
    none = { workflow_ids: [], include_board: false }
    tool = export(**none, tool_ids: [ @source.tools.find_by!(name: "run_tests").id ]).package
    server = export(**none, mcp_server_ids: [ @source.mcp_servers.find_by!(name: "Sentry").id ]).package
    file = export(**none, asset_ids: [ @source.assets.find_by!(name: "Coding standards").id ]).package
    variable = export(**none, config_item_ids: [ @source.config_items.find_by!(name: "TARGET_BRANCH").id ]).package

    assert_equal [ "tool", [ "run_tests" ], [ "SENTRY_TOKEN" ] ],
                 [ tool.kind, tool.section("tools").pluck("name"), tool.definition.dig("requires", "secrets").pluck("name") ]
    assert_equal [ "connector", [ "SENTRY_ORG" ] ], [ server.kind, server.section("variables").pluck("name") ]
    assert_equal [ "files", [ "Coding standards" ] ], [ file.kind, file.section("assets").pluck("name") ]
    assert_equal [ "variables", [ "TARGET_BRANCH" ] ], [ variable.kind, variable.section("variables").pluck("name") ]
    assert_empty Templates::Validator.new(variable).errors
  end

  test "a resource of another project is refused, and nothing about it is told" do
    elsewhere = create(:project, company: @company, owner: @user)
    asset = create(:asset, scope: elsewhere, name: "Elsewhere file")
    tool = create(:tool, scope: elsewhere, name: "elsewhere_tool")
    server = create(:mcp_server, scope: elsewhere, name: "elsewhere-server")

    error = assert_raises(Templates::Exporter::ExportError) do
      export(workflow_ids: [], include_board: false, asset_ids: [ asset.id ], tool_ids: [ tool.id ], mcp_server_ids: [ server.id ])
    end

    messages = error.errors.join("\n")
    assert_match(/file #{asset.id} is not in this project/, messages)
    assert_match(/tool #{tool.id} is not in this project/, messages)
    assert_match(/MCP server #{server.id} is not in this project/, messages)
    assert_no_match(/elsewhere/i, messages)
  end

  test "a workflow that names another project's file does not take the file with it" do
    elsewhere = create(:project, company: @company, owner: @user)
    asset = create(:asset, scope: elsewhere, name: "Elsewhere file")
    # A step is not saved with such a reference today; this is a row from before that rule.
    @source.workflows.sole.steps.order(:position).first.update_column(:instructions, "Read {{asset:#{asset.id}}} first.")

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert_match(/asset #{asset.id} is not in this project/, error.errors.join)
    assert_no_match(/elsewhere/i, error.errors.join)
  end

  test "exporting some workflows without the board leaves column triggers out" do
    result = export(include_board: false)

    assert_nil result.package.board
    assert_equal [ "schedule" ], result.package.section("triggers").pluck("kind")
    assert_equal "workflow", result.package.kind
  end

  test "a project with task fields exports without them and says so" do
    @source.board_fields.create!(label: "Start date", field_type: "date")

    result = export

    assert_match(/task fields are not exported/, result.notes.join)
  end

  test "a one-board project exports its board, and repeats it in the one-board shape older installations read" do
    board = @source.boards.sole
    backlog, design, review, done = board.board_columns.to_a
    board.reorder_columns!([ design.id, backlog.id, review.id, done.id ])

    result = export

    columns = [ { "key" => "tech_design", "name" => "Tech Design", "purpose" => "Write a design note." },
                { "key" => "backlog", "name" => "Backlog", "purpose" => "Tasks ready for development." },
                { "key" => "code_review", "name" => "Code Review", "purpose" => "Review the change." },
                { "key" => "done", "name" => "Done" } ]
    assert_equal columns, result.package.definition["columns"]
    assert_equal [ { "name" => "Dev Team", "key" => "DEV", "columns" => %w[tech_design backlog code_review done] } ],
                 result.package.definition["boards"]
    assert_equal({ "name" => "Dev Team", "columns" => columns }, result.package.board)
    assert_equal "tech_design", result.package.section("triggers").find { |t| t["kind"] == "column" }["column"]
    assert_no_match(/left out/, result.notes.join)
  end

  test "a project of several boards exports every board and every column once, and installs the same way" do
    review = @source.board_columns.named("Code Review").first
    release = create(:board, project: @source, name: "Release", key: "REL")
    release.place!(review)
    staging = create(:board_column, board: release, name: "Staging")
    icebox = create(:board_column, project: @source, name: "Icebox")
    ColumnWorkflowBinding.create!(board_column: staging, workflow: @source.workflows.sole, trigger_mode: "manual")
    create(:board, project: @source, name: "Empty", key: "EMP")

    result = export

    assert_equal [ "Backlog", "Tech Design", "Code Review", "Done", "Staging", "Icebox" ], result.package.columns.pluck("name")
    assert_equal [ [ "Dev Team", "DEV", %w[backlog tech_design code_review done] ], [ "Release", "REL", %w[code_review staging] ] ],
                 result.package.boards.map { |b| b.values_at("name", "key", "columns") }
    assert_nil result.package.board, "a package of several boards leaves the one-board shape out"
    assert_equal %w[tech_design staging], result.package.section("triggers").select { |t| t["kind"] == "column" }.pluck("column")
    assert_includes result.notes, "The board Empty holds no column, so it is left out."

    copy = install(result.package).project
    assert_equal [ [ "Dev Team", "DEV", [ "Backlog", "Tech Design", "Code Review", "Done" ] ], [ "Release", "REL", [ "Code Review", "Staging" ] ] ],
                 copy.boards.map { |board| [ board.name, board.key, board.board_columns.map(&:name) ] }
    assert_empty copy.board_columns.find_by!(name: icebox.name).boards
    assert_equal [ "Staging", "Tech Design" ],
                 ColumnWorkflowBinding.joins(:board_column).where(board_columns: { project_id: copy.id }).map { |b| b.board_column.name }.sort
  end

  test "a tracker trigger exports for any tracker of the installing project" do
    integration = create(:integration, :azure_devops, :active, company: @company, project: @source)
    tracker = create(:project_tracker, integration: integration)
    create(:trigger_binding, project: @source, workflow: @source.workflows.first, project_tracker: tracker,
                             event_type: "tracker.issue.status_changed", aixle_changes: "other_workflows", enabled: false)

    result = export

    entry = result.package.definition["triggers"].find { |t| t["kind"] == "tracker" }
    assert_equal [ "tracker.issue.status_changed", "other_workflows" ], [ entry["event_type"], entry["aixle_changes"] ]
    assert_match(/any tracker of the installing project/, result.notes.join)
  end

  test "a chat trigger exports its messenger as a requirement and installs listening to it" do
    create(:integration, provider: :teams, status: :active, company: @company, project: nil)
    create(:trigger_binding, project: @source, workflow: @source.workflows.first, event_type: "chat.message",
                             filter_predicate: { "provider" => "teams", "text" => { "op" => "starts_with", "value" => "deploy" } },
                             status_reporting: "lifecycle", enabled: false)

    result = export

    entry = result.package.definition["triggers"].find { |t| t["kind"] == "chat" }
    assert_equal [ "teams", "lifecycle" ], entry.values_at("chat_provider", "status_reporting")
    assert_equal({ "text" => { "op" => "starts_with", "value" => "deploy" } }, entry["filter_predicate"])
    assert_includes result.package.definition.dig("requires", "integrations"), "teams"
    copy = install(result.package).project
    installed = TriggerBinding.find_by!(project: copy, event_type: "chat.message")
    assert_equal [ "teams", "lifecycle" ], [ installed.chat_provider, installed.status_reporting ]
  end

  test "a chat trigger's channel stays with its company: not exported, and dropped from an older template" do
    create(:integration, provider: :teams, status: :active, company: @company, project: nil)
    create(:trigger_binding, project: @source, workflow: @source.workflows.first, enabled: false, chat_provider: "teams",
                             filter_predicate: { "text" => "deploy" })

    result = export

    entry = result.package.definition["triggers"].find { |t| t["kind"] == "chat" }
    assert_equal({ "text" => "deploy" }, entry["filter_predicate"])
    assert_match(/its channel is not exported; the installer connects one/, result.notes.join)

    entry["filter_predicate"] = { "channel" => "19:leaked@thread.tacv2", "conversation.type" => "direct", "text" => "deploy" }
    installed = TriggerBinding.find_by!(project: install(result.package).project, event_type: "chat.message")
    assert_equal [ { "text" => "deploy", "provider" => "teams" }, nil, false ],
                 [ installed.filter_predicate, installed.chat_conversation, installed.enabled ]
  end

  test "a workflow using a tracker tool exports a tracker requirement the installer can resolve" do
    tool = create(:tool, :system, name: "tracker_update_issue", requires_integration: Trackers::CAPABILITY)
    step = @source.workflows.sole.steps.order(:position).first
    step.update!(tool_ids: step.tool_ids + [ tool.id ])

    result = export

    assert_includes result.package.definition.dig("requires", "integrations"), Trackers::CAPABILITY
    item = install(result.package).install.setup_items.find_by!(ref: "integration:#{Trackers::CAPABILITY}")
    assert_equal "Connect a task tracker (Jira or Azure DevOps)", Templates::Presenter.setup_item(item)[:label]
  end

  test "an integration attached to a workflow or a step is a required provider, though no tool needs it" do
    coder = create(:integration, :coder, :active, company: @company, project: @source)
    teams = create(:integration, provider: :teams, status: :active, company: @company, project: nil)
    workflow = @source.workflows.first
    workflow.update!(config: workflow.config.merge("base_integration_ids" => [ coder.id ]))
    workflow.steps.order(:position).first.update!(integration_ids: [ teams.id ])

    result = export

    assert_equal %w[coder teams], result.package.definition.dig("requires", "integrations").sort
    refute_includes result.package.definition.to_json, coder.name
  end

  test "page tools travel and turn pages on where they install; tools sessions get on their own and pages stay" do
    page_create = create(:tool, :system, name: "page_create")
    page_publish = create(:tool, :system, name: "page_publish", user_attachable: false)
    step = @source.workflows.sole.steps.order(:position).first
    step.update!(tool_ids: step.tool_ids + [ page_create.id, page_publish.id ], page_ids: [ create(:page, project: @source).id ])
    Pages::Urls.stubs(:enabled?).returns(true)

    result = export

    assert_equal %w[board_add_comment page_create], result.package.section("tools").filter_map { |tool| tool["platform"] }.sort
    assert_includes result.notes, "Workflow Delivery has pages attached, which are not exported: a page belongs to this " \
                                  "project, so steps that read or edit one start without it."
    assert install(result.package).project.interactive_pages_enabled?
  end

  test "a pull request tool and a Slack button trigger export to a package that validates" do
    tool = create(:tool, :system, name: "pull_request_get", requires_integration: PullRequests::CAPABILITY)
    step = @source.workflows.sole.steps.order(:position).first
    step.update!(tool_ids: step.tool_ids + [ tool.id ])
    create(:trigger_binding, project: @source, workflow: @source.workflows.sole, created_by: @user,
                             event_type: Chat::ACTION_EVENT_TYPE, enabled: false, clickable_by: :anyone, lock_buttons: false,
                             filter_predicate: { "provider" => "slack", "action.id" => "review_approve" })

    result = export

    assert_includes result.package.definition.dig("requires", "integrations"), PullRequests::CAPABILITY
    entry = result.package.definition["triggers"].find { |trigger| trigger["event_type"] == Chat::ACTION_EVENT_TYPE }
    assert_equal [ "anyone", false ], entry.values_at("clickable_by", "lock_buttons")
  end
end
