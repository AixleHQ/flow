# frozen_string_literal: true

require "test_helper"

class PersonalMCPTemplatesTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @token = @user.regenerate_mcp_token!
    create(:tool, :system, name: "board_add_comment")
    package = Templates::Package.from_directory(Rails.root.join("test/fixtures/files/templates/dev-team-sdlc"))
    @template = CatalogTemplate.new.assign_package(package, commit_sha: "c" * 40).tap(&:save!)
  end

  def call_tool(name, args = {})
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }
    response.parsed_body
  end

  def payload(body) = JSON.parse(body.dig("result", "content").first["text"])
  def text(body) = body.dig("result", "content").map { |c| c["text"] }.join(" ")

  test "search and get describe the catalog without installing anything" do
    results = payload(call_tool("search_template_catalog", { query: "delivery" }))["results"]
    assert_equal [ "acme/dev-team-sdlc" ], results.pluck("identifier")
    assert_equal({ "integrations" => [ "github" ] }, results.first["requires"].slice("integrations"))

    detail = payload(call_tool("get_template", { template: "acme/dev-team-sdlc" }))
    assert_equal [ "Backlog", "Tech Design", "Code Review", "Done" ], detail["board_columns"]
    assert_equal %w[default_branch review_language], detail["inputs"].pluck("key")
    assert detail["runs_third_party_images"]
  end

  test "a dry run returns the plan and writes nothing" do
    assert_no_difference -> { Project.count } do
      body = call_tool("install_template", { template: "acme/dev-team-sdlc", company_id: @company.id,
                                             idempotency_key: "a", dry_run: true })
      plan = payload(body)["plan"]
      assert_equal "new_project", plan["target"]
      assert plan["resolved"]
    end
  end

  test "install creates the project and never echoes the secret back" do
    body = call_tool("install_template", { template: "acme/dev-team-sdlc", company_id: @company.id, idempotency_key: "b",
                                           version: @template.version, commit_sha: @template.commit_sha,
                                           secrets: { "SENTRY_TOKEN" => "tok-secret-value" } })

    result = payload(body)
    project = Project.find(result["project_id"])
    assert_equal @user, project.owner
    assert_match %r{/company/#{project.company.slug}/projects/#{project.id}/template_installs/#{result['template_install_id']}\z},
                 result["checklist_url"]
    assert_not_includes text(body), "tok-secret-value"
  end

  test "into a project with a board, install_template lists the open choices and installs once they are given" do
    project = create(:project, company: @company, owner: @user)
    Board.create_from_columns(project: project, columns: [ { name: "Backlog" } ])
    args = { template: "acme/dev-team-sdlc", project_id: project.id, idempotency_key: "h" }

    plan = payload(call_tool("install_template", args.merge(dry_run: true)))["plan"]
    assert_equal [ "choose", [ { "key" => "DEF", "name" => "Default" } ] ], plan.values_at("board_action", "project_boards")
    assert_equal [ { "key" => "DEV", "name" => "Dev Team", "columns" => %w[backlog design review done], "errors" => [] } ],
                 plan["boards"]
    assert_equal({ "key" => "backlog", "name" => "Backlog", "action" => "reuse", "existing_id" => project.board_columns.sole.id },
                 plan["columns"].first)

    refused = call_tool("install_template", args)
    assert refused.dig("result", "isError")
    assert_match(/^- Template board Dev Team \(DEV\), columns Backlog, Tech Design, Code Review, Done: choose "new" .* "merge" with "target_board" one of DEF \(Default\)\.$/,
                 text(refused))
    assert_empty project.workflows

    body = call_tool("install_template", args.merge(boards: { "DEV" => { "action" => "merge", "target_board" => "DEF" } }))
    assert_not body.dig("result", "isError"), text(body)
    assert payload(body)["installed"]
    assert_equal [ "Backlog", "Tech Design", "Code Review", "Done" ], project.boards.sole.board_columns.map(&:name)
    assert_equal [ "Delivery" ], project.workflows.pluck(:name)
  end

  test "publish_template for the community packages a project and refuses what it cannot carry" do
    project = Project.find(payload(call_tool("install_template", { template: "acme/dev-team-sdlc", company_id: @company.id,
                                                                    idempotency_key: "e" }))["project_id"])
    args = { project_id: project.id, target: "community", namespace: "acme", slug: "my-delivery", name: "My delivery",
             whole_project: true }

    body = call_tool("publish_template", args)
    assert_not body.dig("result", "isError"), text(body)
    exported = payload(body)
    assert_equal "templates/acme/my-delivery", exported["directory"]
    assert_match(/slug: my-delivery/, exported["template_yaml"])
    assert_includes exported["files"].pluck("path"), "snapshots/skills/code_review.md"
    assert_equal({ "repository" => "AixleHQ/flow-templates", "branch" => "main", "directory" => "templates/acme/my-delivery" },
                 exported["publish"].slice("repository", "branch", "directory"))
    assert(exported["notes"].any? { |note| note.include?("README.md and SETUP.md") })

    project.mcp_servers.find_by!(name: "Sentry").update!(headers: { "X-Org" => "acme" })
    refused = call_tool("publish_template", args)
    assert refused.dig("result", "isError")
    assert_match(/X-Org holds a literal value/, text(refused))
  end

  test "publish_template without a target publishes nothing and lists the catalogs to ask about" do
    project = create(:project, company: @company, owner: @user)

    result = payload(call_tool("publish_template", { project_id: project.id }))

    assert_equal false, result["published"] # rubocop:disable Minitest/RefuteFalse
    assert_equal %w[community company], result["targets"].pluck("target")
    assert_match(/Ask the user/, result["next"])
  end

  test "a company template is previewed, published on the preview's digest, then found and installed by colleagues" do
    project = Project.find(payload(call_tool("install_template", { template: "acme/dev-team-sdlc", company_id: @company.id,
                                                                    idempotency_key: "f" }))["project_id"])
    workflow = project.workflows.find_by!(name: "Delivery")
    args = { project_id: project.id, target: "company", name: "Delivery", workflow_ids: [ workflow.id ] }

    preview = assert_no_difference(-> { CatalogTemplate.count }) { payload(call_tool("publish_template", args))["preview"] }
    assert_match(/Everyone in #{@company.name}/, preview["audience"])
    assert_equal [ "Delivery" ], preview["contents"]["workflows"]

    published = payload(call_tool("publish_template", args.merge(confirm: preview["digest"])))
    assert published["published"]
    assert_equal preview["identifier"], published["identifier"]

    colleague = create(:user, :employee, :onboarding_completed, company: @company)
    @token = colleague.regenerate_mcp_token!
    found = payload(call_tool("search_template_catalog", { source: "company" }))["results"]
    assert_equal [ published["identifier"] ], found.pluck("identifier")
    dry_run = payload(call_tool("install_template", { template: published["identifier"], company_id: @company.id,
                                                      idempotency_key: "g", dry_run: true }))
    assert dry_run["plan"]["resolved"]

    @token = create(:user, :employee, :onboarding_completed).regenerate_mcp_token!
    assert call_tool("get_template", { template: published["identifier"] }).dig("result", "isError")
    assert_empty payload(call_tool("search_template_catalog", { source: "company" }))["results"]
  end

  test "the publish-template skill names the repository and the validator" do
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "resources/read",
                   params: { uri: "skill://publish-template/SKILL.md" } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }

    guide = response.parsed_body.dig("result", "contents", 0, "text")
    assert_match(%r{AixleHQ/flow-templates}, guide)
    assert_match(/bin\/validate/, guide)
  end

  test "a stale version is refused as a tool error" do
    body = call_tool("install_template", { template: "acme/dev-team-sdlc", company_id: @company.id, idempotency_key: "c",
                                           version: @template.version + 1 })

    assert body.dig("result", "isError")
    assert_match(/changed since you opened it/, text(body))
  end
end
