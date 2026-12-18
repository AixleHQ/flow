# frozen_string_literal: true

require "test_helper"

class Templates::InstallerTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  FIXTURE = Rails.root.join("test/fixtures/files/templates/dev-team-sdlc")

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    create(:tool, :system, name: "board_add_comment")
    @template = catalog_template(Templates::Package.from_directory(FIXTURE))
  end

  def catalog_template(package)
    CatalogTemplate.new.assign_package(package, commit_sha: SecureRandom.hex(20)).tap(&:save!)
  end

  def installer(template: @template, target: { company: @company }, key: "k1", **options)
    Templates::Installer.new(catalog_template: template, user: @user, target: target, idempotency_key: key, **options)
  end

  # A small workflow-kind package, installable into an existing project.
  def workflow_package(persona: "Reviews diffs.")
    Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => "pr-review", "version" => 1, "name" => "PR review",
      "agents" => [ { "key" => "reviewer", "name" => "reviewer", "title" => "Reviewer", "persona" => persona } ],
      "workflows" => [ { "key" => "review", "name" => "Review", "steps" => [
        { "key" => "read", "name" => "Read the diff", "agent" => "reviewer", "instructions" => "Read it." }
      ] } ]
    })
  end

  # A workflow whose step publishes a page and asks for its review.
  def pages_package
    definition = workflow_package.definition.deep_dup.merge(
      "slug" => "design-review", "name" => "Design review",
      "tools" => [ { "key" => "page", "platform" => "page_create" }, { "key" => "review", "platform" => "request_review" } ]
    )
    definition["workflows"].first["steps"].first.merge!(
      "tools" => %w[page review], "instructions" => 'Publish the design, then request_review(on_pass: "Build").'
    )
    Templates::Package.new(definition: definition)
  end

  def create_page_tools
    create(:tool, :system, name: "page_create")
    create(:tool, :system, name: "request_review")
  end

  # Two boards over five columns: Ready for QA sits on both, Icebox on none.
  # The QA smoke test runs when a task enters Ready for QA.
  def boards_package
    Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => "dev-and-qa", "version" => 1, "name" => "Dev and QA",
      "columns" => [ { "key" => "ready_for_dev", "name" => "Ready for dev" }, { "key" => "in_progress", "name" => "In progress" },
                     { "key" => "ready_for_qa", "name" => "Ready for QA" }, { "key" => "testing", "name" => "Testing" },
                     { "key" => "done", "name" => "Done" }, { "key" => "icebox", "name" => "Icebox" } ],
      "boards" => [ { "name" => "Dev", "key" => "DEV", "columns" => %w[ready_for_dev in_progress ready_for_qa] },
                    { "name" => "QA", "key" => "QA", "columns" => %w[ready_for_qa testing done] } ],
      "workflows" => [ { "key" => "smoke", "name" => "QA smoke test", "steps" => [
        { "key" => "check", "name" => "Check", "instructions" => "Run the smoke test." }
      ] } ],
      "triggers" => [ { "kind" => "column", "workflow" => "smoke", "column" => "ready_for_qa", "trigger_mode" => "manual" } ]
    })
  end

  def project_with_board(name: "Dev", key: "DEV", columns: [ "Backlog" ])
    project = create(:project, company: @company, owner: @user)
    Board.create_from_columns(project: project, name: name, key: key, columns: columns.map { |c| { name: c } })
    project
  end

  def board_layout(project) = project.boards.map { |board| [ board.name, board.key, board.board_columns.map(&:name) ] }

  test "a project template installs as a new project with every resource wired by id" do
    result = installer(inputs: { "review_language" => "German" }).apply

    project = result.project
    assert result.created
    assert_equal "Dev team SDLC", project.name
    assert_equal @user, project.owner
    assert_equal "Delivery pipeline for main-based repositories.", project.description
    assert_equal [ [ "Dev Team", "DEV", [ "Backlog", "Tech Design", "Code Review", "Done" ] ] ], board_layout(project),
                 "a package of one board keeps its board's name and takes a key derived from it"

    agent = project.agents.find_by!(name: "architect")
    assert_equal "Answer in German.", agent.principles
    assert_equal "manual", project.skills.find_by!(name: "house-style").origin
    registry_skill = project.skills.find_by!(name: "code-review")
    assert_equal "acme/skills@code-review", registry_skill.package
    assert_match(/Read the diff/, registry_skill.content)
    assert_equal registry_skill.content, registry_skill.files["SKILL.md"],
                 "the reviewed directory is installed, so a session never fetches the skill live"

    linear = project.mcp_servers.find_by!(connector_name: "app.linear/linear")
    assert_equal "https://mcp.linear.app/mcp", linear.url
    sentry = project.mcp_servers.find_by!(name: "Sentry")
    assert_equal({ "X-Org" => "config_item:SENTRY_ORG" }, sentry.headers)
    tool = project.tools.find_by!(name: "run_tests")
    assert_equal [ "/workspace/run.sh" ], tool.tool_files.map(&:path)
    assert_equal "Coding standards", project.assets.sole.name

    assert_equal "main", project.config_items.find_by!(name: "TARGET_BRANCH").value
    assert_nil project.config_items.find_by(name: "SENTRY_TOKEN"), "a secret without a value creates no row"

    workflow = project.workflows.sole
    design, implement = workflow.steps.order(:position).to_a
    assert_equal agent.id, design.agent_id
    assert_equal [ registry_skill.id ], design.skill_ids
    assert_equal [ Tool.find_by!(name: "board_add_comment").id ], design.tool_ids
    assert_equal [ design.id ], implement.depends_on_step_ids
    assert_equal [ linear.id ], implement.mcp_server_ids
    assert_equal "Write the design note in German.", design.instructions
    assert_equal [ sentry.id ], workflow.base_mcp_server_ids
    assert_equal [], workflow.base_config_item_ids
    assert_equal false, workflow.inherit_all_project_resources # rubocop:disable Minitest/RefuteFalse
  end

  test "everything an install creates starts its version history, attributed to the installer" do
    project = installer.apply.project

    workflow = project.workflows.sole
    version = workflow.entity_versions.sole
    assert_equal [ "created", @user, "ui" ], [ version.event.to_s, version.author, version.source.to_s ]
    assert_equal workflow.steps.not_deleted.pluck(:name), version.snapshot["steps"].pluck("name")
    [ project.agents.find_by!(name: "architect"), project.skills.find_by!(name: "house-style"),
      project.tools.find_by!(name: "run_tests"), project.mcp_servers.find_by!(name: "Sentry") ].each do |record|
      assert_equal 1, record.current_version_number, "#{record.class.name} #{record.id} has no version"
    end
  end

  test "every trigger is installed inactive and the checklist records how to activate it" do
    project = installer.apply.project

    column_trigger = ColumnWorkflowBinding.joins(:board_column).find_by!(board_columns: { project_id: project.id })
    assert_equal "manual", column_trigger.trigger_mode
    assert_equal "Tech Design", column_trigger.board_column.name
    schedule = project.workflows.sole.trigger_bindings.sole
    assert_equal false, schedule.enabled # rubocop:disable Minitest/RefuteFalse
    assert_equal "Backlog", BoardColumn.find(schedule.subject_column_id).name

    items = project.template_installs.sole.setup_items.index_by(&:ref)
    assert_equal "auto", items["trigger:0"].detail["activate_mode"]
    assert_equal column_trigger.id, items["trigger:0"].detail["trigger_id"]
    sentry = project.mcp_servers.find_by!(name: "Sentry")
    assert_equal %W[integration:github oauth:#{sentry.id} repository:app_repo secret:SENTRY_TOKEN trigger:0 trigger:1],
                 items.keys.sort, "the declared-OAuth server gets its sign-in item at install, before any probe"
    assert_equal [ project.workflows.sole.id ], items["secret:SENTRY_TOKEN"].detail.dig("attach_to", "workflow_ids")
  end

  test "records provenance, counts the install and probes the created servers after commit" do
    assert_enqueued_with(job: Templates::ProbeServersJob) do
      @result = installer.apply
    end

    install = @result.install
    assert_equal [ @template.identifier, @template.version, @template.commit_sha, @template.package_digest ],
                 [ install.identifier, install.version, install.commit_sha, install.package_digest ]
    assert_equal 1, @template.reload.install_count
  end

  test "a secret typed on the install page becomes an encrypted config item and leaves no checklist entry" do
    project = installer(secrets: { "SENTRY_TOKEN" => "tok-123" }).apply.project

    token = project.config_items.find_by!(name: "SENTRY_TOKEN")
    assert_predicate token, :secret?
    assert_equal "tok-123", token.decrypted_value
    assert_equal [ token.id ], project.workflows.sole.base_config_item_ids
    assert_nil project.template_installs.sole.setup_items.find_by(ref: "secret:SENTRY_TOKEN")
  end

  test "the same idempotency key returns the first install instead of a second project" do
    first = installer.apply

    second = installer.apply

    assert_not second.created
    assert_equal first.install, second.install
    assert_equal 1, @company.projects.where(name: "Dev team SDLC").count
  end

  test "a plan that changed since it was confirmed is refused" do
    project = create(:project, company: @company, owner: @user)
    template = catalog_template(workflow_package)
    confirmed = installer(template: template, target: { project: project }).plan.digest
    create(:agent, scope: project, name: "reviewer", title: "Reviewer", persona: "Reviews diffs.",
                   principles: nil, communication_style: nil)

    assert_raises(Templates::Installer::PlanChanged) do
      installer(template: template, target: { project: project }, confirmed_digest: confirmed).apply
    end
  end

  test "a page opened on an older version is refused" do
    error = assert_raises(Templates::Planner::StaleTemplate) do
      installer(expected: { version: @template.version - 1 }).plan
    end
    assert_match(/changed since you opened it/, error.message)
  end

  test "a revoked template cannot be installed" do
    @template.update!(revoked_at: Time.current, revocation_reason: "Broken image.")

    error = assert_raises(Templates::Planner::NotInstallable) { installer.plan }
    assert_match(/Broken image/, error.message)
  end

  test "a required input left blank stops the install, not the plan the install page shows" do
    definition = @template.definition.deep_dup
    definition["inputs"] << { "key" => "staging_url", "label" => "Staging URL", "type" => "string", "required" => true }
    @template.update!(definition: definition)

    assert_equal "", installer.plan(require_inputs: false).inputs["staging_url"]
    error = assert_raises(Templates::Planner::InvalidInputs) { installer.apply }
    assert_match(/Staging URL is required/, error.message)

    assert_difference -> { Project.count }, 1 do
      installer(key: "k2", inputs: { "staging_url" => "https://staging.example.com" }).apply
    end
  end

  test "a viewer cannot install" do
    @user.company_memberships.update_all(role: "viewer")

    assert_raises(Templates::Planner::NotAllowed) { installer.plan }
  end

  test "a project template installs into an existing project with no board as it would into a new one" do
    project = create(:project, company: @company, owner: @user, description: "Ours.")

    result = installer(target: { project: project }).apply

    assert_equal project, result.project
    assert_equal "Ours.", project.reload.description
    assert_equal [ [ "Dev Team", "DEV", [ "Backlog", "Tech Design", "Code Review", "Done" ] ] ], board_layout(project)
    assert_equal [ "Delivery" ], project.workflows.pluck(:name)
  end

  test "a template of several boards gives a new project every board, sharing the columns both hold" do
    project = installer(template: catalog_template(boards_package)).apply.project

    assert_equal [ [ "Dev", "DEV", [ "Ready for dev", "In progress", "Ready for QA" ] ],
                   [ "QA", "QA", [ "Ready for QA", "Testing", "Done" ] ] ], board_layout(project)
    assert_equal 1, project.board_columns.named("Ready for QA").count
    assert_empty project.board_columns.find_by!(name: "Icebox").boards
    created = project.board_activities.where(event_type: "board_created").sole
    assert_equal [ "QA", @user ], [ created.metadata["name"], created.actor ]
    trigger = ColumnWorkflowBinding.joins(:board_column).find_by!(board_columns: { project_id: project.id })
    assert_equal [ "Ready for QA", "QA smoke test" ], [ trigger.board_column.name, trigger.workflow.name ]
  end

  test "into a project with boards nothing installs until every template board has a choice" do
    project = project_with_board
    template = catalog_template(boards_package)

    error = assert_no_difference -> { Board.count } do
      assert_no_difference(-> { BoardColumn.count }) do
        assert_raises(Templates::Installer::OpenChoices) { installer(template: template, target: { project: project }).apply }
      end
    end

    assert_equal [ 'Template board Dev (DEV), columns Ready for dev, In progress, Ready for QA: choose "new" (a board ' \
                   'of its own, "name" and "key" default to Dev and DEV) or "merge" with "target_board" one of DEV (Dev).',
                   'Template board QA (QA), columns Ready for QA, Testing, Done: choose "new" (a board of its own, ' \
                   '"name" and "key" default to QA and QA) or "merge" with "target_board" one of DEV (Dev).' ],
                 error.message.split("\n")
    assert_empty project.workflows
  end

  test "a new board whose name or key the project already uses is refused in the boards' words until another is given" do
    project = project_with_board(name: "QA", key: "QA", columns: [ "Done" ])
    template = catalog_template(boards_package)
    boards = { "DEV" => { "action" => "new" }, "QA" => { "action" => "new" } }

    plan = installer(template: template, target: { project: project }, boards: boards).plan
    assert_equal [ "QA already exists. Pick another name.", "QA is already used by QA." ], plan.boards.last.errors
    assert_empty plan.boards.first.errors
    error = assert_raises(Templates::Installer::OpenChoices) do
      installer(template: template, target: { project: project }, boards: boards).apply
    end
    assert_equal "Template board QA (QA): QA already exists. Pick another name. QA is already used by QA.", error.message

    clash = boards.merge("QA" => { "action" => "new", "name" => "Dev", "key" => "dev" })
    assert_equal [ "Dev already exists. Pick another name.", "DEV is already used by Dev." ],
                 installer(template: template, target: { project: project }, boards: clash).plan.boards.last.errors

    boards["QA"].merge!("name" => "QA two", "key" => "qa2")
    installer(template: template, target: { project: project }, boards: boards, workflow_choice: {}).apply

    assert_equal [ [ "QA", "QA", [ "Done" ] ], [ "Dev", "DEV", [ "Ready for dev", "In progress", "Ready for QA" ] ],
                   [ "QA two", "QA2", [ "Ready for QA", "Testing", "Done" ] ] ], board_layout(project)
    assert_equal 1, project.board_columns.named("Done").count, "the project's Done is shared, not copied"
  end

  test "a merge appends the template board's columns the board lacks to its end, in template order" do
    project = project_with_board(columns: [ "Backlog", "ready for QA" ])
    ops = create(:board, project: project, name: "Ops", key: "OPS")
    done = create(:board_column, board: ops, name: "Done")
    template = catalog_template(boards_package)
    boards = { "QA" => { "action" => "merge", "target_board" => "dev" }, "DEV" => { "action" => "merge", "target_board" => "DEV" } }

    installer(template: template, target: { project: project }, boards: boards).apply

    assert_equal [ [ "Dev", "DEV", [ "Backlog", "ready for QA", "Ready for dev", "In progress", "Testing", "Done" ] ],
                   [ "Ops", "OPS", [ "Done" ] ] ], board_layout(project)
    assert_equal [ done.id ], project.board_columns.named("Done").ids
    assert_equal 2, project.board_activities.where(event_type: "board_updated").count
    assert_empty project.board_activities.where(event_type: "board_created")
  end

  test "a merge into a board the project does not have is refused with its boards" do
    project = project_with_board
    template = catalog_template(boards_package)
    boards = { "DEV" => { "action" => "merge", "target_board" => "DEV" }, "QA" => { "action" => "merge", "target_board" => "QA" } }

    error = assert_raises(Templates::Installer::OpenChoices) do
      installer(template: template, target: { project: project }, boards: boards).apply
    end

    assert_equal "Template board QA (QA): no board QA: this project has Dev (DEV).", error.message
  end

  test "a reused column that runs another workflow keeps it, and the template's installs on no column" do
    project = project_with_board(columns: [ "Ready for QA" ])
    own = create(:workflow, scope: project, name: "Release check")
    column = project.board_columns.sole
    ColumnWorkflowBinding.create!(board_column: column, workflow: own, trigger_mode: "manual")
    template = catalog_template(boards_package)
    boards = { "DEV" => { "action" => "merge", "target_board" => "DEV" }, "QA" => { "action" => "new", "key" => "QA" } }

    error = assert_raises(Templates::Installer::OpenChoices) do
      installer(template: template, target: { project: project }, boards: boards).apply
    end
    assert_equal "Column Ready for QA (ready_for_qa) runs Release check in this project, and the template runs QA smoke " \
                 'test there: choose "project" to keep Release check (QA smoke test installs on no column) or ' \
                 '"template" to run QA smoke test.', error.message

    result = installer(template: template, target: { project: project }, boards: boards,
                       workflow_choice: { "ready_for_qa" => "project" }).apply

    assert_equal own, column.reload.column_workflow_binding.workflow
    smoke = project.workflows.find_by!(name: "QA smoke test")
    assert_not ColumnWorkflowBinding.exists?(workflow: smoke)
    assert_not result.install.setup_items.exists?(kind: "trigger")
  end

  test "a reused column that runs another workflow can run the template's instead" do
    project = project_with_board(columns: [ "Ready for QA" ])
    own = create(:workflow, scope: project, name: "Release check")
    column = project.board_columns.sole
    ColumnWorkflowBinding.create!(board_column: column, workflow: own, trigger_mode: "auto")
    template = catalog_template(boards_package)
    boards = { "DEV" => { "action" => "merge", "target_board" => "DEV" }, "QA" => { "action" => "new" } }

    result = installer(template: template, target: { project: project }, boards: boards,
                       workflow_choice: { "ready_for_qa" => "template" }).apply

    binding = column.reload.column_workflow_binding
    assert_equal [ "QA smoke test", "manual" ], [ binding.workflow.name, binding.trigger_mode ]
    assert_not ColumnWorkflowBinding.exists?(workflow: own)
    assert_equal binding.id, result.install.setup_items.find_by!(kind: "trigger").detail["trigger_id"]
  end

  test "into an existing project, an identical agent is reused and a different one is a conflict until resolved" do
    project = create(:project, company: @company, owner: @user)
    existing = create(:agent, scope: project, name: "reviewer", title: "Reviewer", persona: "Something else.",
                              principles: nil, communication_style: nil)
    template = catalog_template(workflow_package)
    target = { project: project }

    assert_equal "conflict", installer(template: template, target: target).plan.item("agents", "reviewer").action
    assert_raises(Templates::Installer::UnresolvedConflicts) { installer(template: template, target: target).apply }

    copied = installer(template: template, target: target, key: "k2", resolutions: { "agents.reviewer" => "copy" }).apply
    copy = project.agents.find_by!(name: "reviewer_2")
    assert_equal copy.id, project.workflows.sole.steps.sole.agent_id
    assert_equal "Reviews diffs.", copy.persona

    existing.update!(persona: "Reviews diffs.")
    reused = installer(template: template, target: target, key: "k3").plan
    assert_equal "reuse", reused.item("agents", "reviewer").action
    assert copied.created
  end

  test "an agent template adds just the agent to an existing project" do
    project = create(:project, company: @company, owner: @user)
    definition = workflow_package.definition.except("workflows").merge("slug" => "reviewer-agent", "name" => "Reviewer")
    template = catalog_template(Templates::Package.new(definition: definition))

    installer(template: template, target: { project: project }).apply

    assert_equal "agent", template.kind
    assert_equal [ "reviewer" ], project.agents.pluck(:name)
    assert_empty project.workflows
  end

  test "an update writes a newer version onto the project an earlier install made, and leaves its triggers alone" do
    project = installer(inputs: { "review_language" => "German" }).apply.project
    workflow = project.workflows.sole
    design = workflow.steps.find_by!(name: "Tech design")
    implement = workflow.steps.find_by!(name: "Implement")
    workflow.steps.update_all(allow_non_interactive: true)
    schedule = workflow.trigger_bindings.sole
    schedule.update!(enabled: true)

    package = Templates::Package.from_directory(FIXTURE)
    package.definition["version"] = 4
    package.definition["agents"].first["persona"] = "Designs systems, then reviews them."
    steps = package.definition["workflows"].first["steps"]
    steps.first["instructions"] = "Write the design note."
    steps << { "key" => "review", "name" => "Review", "agent" => "architect", "depends_on" => [ "implement" ],
               "allow_non_interactive" => true, "instructions" => "Review what {{step:implement}} opened." }
    @template.assign_package(package, commit_sha: SecureRandom.hex(20)).save!

    result = installer(target: { project: project }, key: "k2", replace: true,
                       inputs: { "review_language" => "German" }).apply

    assert_equal project, result.project
    assert_equal [ "Designs systems, then reviews them." ], project.agents.where(name: "architect").pluck(:persona)
    assert_equal [ workflow.id ], project.workflows.pluck(:id)
    live = workflow.steps.not_deleted.order(:position).to_a
    assert_equal [ design.id, implement.id ], live.first(2).map(&:id), "a step of the same name keeps its row"
    assert_equal "Write the design note.", live.first.instructions
    assert_equal "Review what {{step:#{implement.id}}} opened.", live.last.instructions
    assert_equal [ implement.id ], live.last.depends_on_step_ids
    assert live.first.allow_non_interactive, "a setting the package leaves out stays as the client set it"
    assert schedule.reload.enabled, "the client's triggers are left as they were"
    assert_equal 1, workflow.trigger_bindings.count
    assert_equal [ [ "Dev Team", "DEV", [ "Backlog", "Tech Design", "Code Review", "Done" ] ] ], board_layout(project),
                 "the template's board merges into the board the earlier install made"
    assert_equal [ 3, 4 ], project.template_installs.order(:id).pluck(:version)
  end

  test "a second workflow install into the same project gets a suffixed name" do
    project = create(:project, company: @company, owner: @user)
    template = catalog_template(workflow_package)

    installer(template: template, target: { project: project }).apply
    installer(template: template, target: { project: project }, key: "k2").apply

    assert_equal [ "Review", "Review (2)" ], project.workflows.order(:id).pluck(:name)
    assert_equal 1, project.agents.count, "the identical agent is reused, not copied"
  end

  test "a one-board package merges into a board for a collaborator, not just the owner" do
    project = project_with_board(name: "Default", key: "DEF")
    board_template = catalog_template(Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => "release-board", "version" => 1, "name" => "Release board",
      "board" => { "columns" => [ { "key" => "backlog", "name" => "Backlog" }, { "key" => "qa", "name" => "QA" } ] }
    }))

    collaborator = create(:user, :employee, :onboarding_completed, company: @company)
    project.add_collaborator(collaborator)
    result = Templates::Installer.new(catalog_template: board_template, user: collaborator, target: { project: project },
                                      boards: { "DEF" => { "action" => "merge", "target_board" => "DEF" } },
                                      idempotency_key: "c1").apply
    assert_equal [ [ "Default", "DEF", %w[Backlog QA] ] ], board_layout(project)
    assert_not result.install.setup_items.exists?(kind: "board")
  end

  test "a one-board package installs as a new board keyed from its name, and asks for another key when that is taken" do
    project = project_with_board(name: "Releases", key: "REL")
    board_template = catalog_template(Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => "release-board", "version" => 1, "name" => "Release board",
      "board" => { "name" => "Release train", "columns" => [ { "key" => "staging", "name" => "Staging" } ] }
    }))
    target = { project: project }

    plan = installer(template: board_template, target: target, boards: { "REL" => { "action" => "new" } }).plan
    assert_equal [ "REL is already used by Releases." ], plan.boards.sole.errors

    installer(template: board_template, target: target, boards: { "REL" => { "action" => "new", "key" => "TRAIN" } }).apply
    assert_equal [ [ "Releases", "REL", [ "Backlog" ] ], [ "Release train", "TRAIN", [ "Staging" ] ] ], board_layout(project)
  end

  test "steps that publish pages get a new project with pages on, and an existing project a checklist item" do
    create_page_tools
    Pages::Urls.stubs(:enabled?).returns(true)
    template = catalog_template(pages_package)

    assert installer(template: template).apply.project.interactive_pages_enabled?

    project = create(:project, company: @company, owner: @user)
    result = installer(template: template, target: { project: project }, key: "k2").apply
    assert_not project.reload.interactive_pages_enabled?, "a settings change is left to the checklist"
    assert result.install.setup_items.exists?(kind: "pages", ref: "pages")

    project.update!(interactive_pages_enabled: true)
    assert_nil installer(template: template, target: { project: project }, key: "k3").plan.pages
  end

  test "without a pages domain, steps that publish pages install with a warning and pages off" do
    create_page_tools
    Pages::Urls.stubs(:enabled?).returns(false)
    template = catalog_template(pages_package)

    assert_includes installer(template: template).plan.warnings,
                    "This installation has no pages domain, so the steps that publish pages run without the page tools."
    assert_not installer(template: template).apply.project.interactive_pages_enabled?
  end

  test "a route to a column the board lacks is warned about" do
    create_page_tools
    project = create(:project, company: @company, owner: @user)
    board = Board.create_from_columns(project: project, columns: [ { name: "Building" } ])
    template = catalog_template(pages_package)

    assert_includes installer(template: template, target: { project: project }).plan.warnings,
                    "Steps route tasks to the column Build, which is not in this project: add it, or edit the steps' " \
                    "instructions to name one of the project's columns."

    create(:board_column, board: board, name: "Build")
    assert_empty installer(template: template, target: { project: project }).plan.warnings.grep(/column/)
  end

  test "a platform tool turned off on this installation installs with a warning" do
    create_page_tools
    Tool.find_by!(name: "request_review").update!(enabled: false)

    plan = installer(template: catalog_template(pages_package)).plan

    assert_includes plan.warnings,
                    "The platform tool request_review is turned off on this installation, so the steps that list it run without it."
  end
end
