# frozen_string_literal: true

require "test_helper"

# Personal MCP: config items (secret-safe), repositories, assets, project
# settings and project creation.
class PersonalMCPProjectConfigTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :admin, company: create(:company))
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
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

  test "config item CRUD masks secret values" do
    created = payload(call_tool("create_config_item",
                                { project_id: @project.id, name: "API_KEY", value: "s3cr3t", item_type: "secret" }))
    id = created["id"]

    listed = payload(call_tool("list_config_items", { project_id: @project.id }))["config_items"]
    row = listed.find { |c| c["id"] == id }
    assert_equal "secret", row["item_type"]
    refute_equal "s3cr3t", row["value"] # masked, never the plaintext

    assert_not error?(call_tool("update_config_item", { project_id: @project.id, config_item_id: id, description: "key" }))
    assert_not error?(call_tool("delete_config_item", { project_id: @project.id, config_item_id: id }))
    assert_not ConfigItem.exists?(id)
  end

  test "a repository the connection can see but not clone is refused" do
    integration = create(:integration, company: @company, project: @project, provider: :github,
                                       status: :active, connected_by: @user)
    fake = FakeGithub::RepositoryService.new(integration,
                                             refused: { "org/kb" => "Resource not accessible by personal access token" })
    RepositoryService.stubs(:for).returns(fake)

    body = call_tool("create_repository", { project_id: @project.id, full_name: "org/kb",
                                            clone_url: "https://github.com/org/kb.git", integration_id: integration.id })

    assert error?(body)
    assert_match(/cannot read org\/kb.*Resource not accessible by personal access token/, body.dig("result", "content").map { |c| c["text"] }.join("\n"))
    assert_nil Repository.find_by(full_name: "org/kb")
  end

  test "repository CRUD" do
    integration = create(:integration, company: @company, project: @project, provider: :github,
                         status: :active, connected_by: @user)
    created = payload(call_tool("create_repository",
                                { project_id: @project.id, full_name: "org/repo",
                                  clone_url: "https://github.com/org/repo.git", integration_id: integration.id }))
    id = created["id"]
    assert_not error?(call_tool("update_repository", { project_id: @project.id, repository_id: id, purpose: "docs" }))
    assert_not error?(call_tool("delete_repository", { project_id: @project.id, repository_id: id }))
    assert_not Repository.exists?(id)
  end

  test "list_assets returns project assets" do
    asset = create(:asset, scope: @project, name: "brief.md")

    row = payload(call_tool("list_assets", { project_id: @project.id }))["assets"].sole

    assert_equal({ "id" => asset.id, "name" => "brief.md", "updated_at" => asset.updated_at.as_json }, row)
  end

  test "list_repositories returns the project's repositories" do
    repository = create(:repository, scope: @project, full_name: "org/app", purpose: "The product code")

    rows = payload(call_tool("list_repositories", { project_id: @project.id }))["repositories"]

    assert_equal [ { "id" => repository.id, "full_name" => "org/app", "display_name" => "org/app",
                     "source_branch" => "main", "is_private" => false,
                     "integration_id" => repository.integration_id, "purpose" => "The product code" } ], rows
  end

  test "update_project_settings changes the project" do
    assert_not error?(call_tool("update_project_settings", { project_id: @project.id, description: "new desc" }))
    assert_equal "new desc", @project.reload.description
  end

  test "create_project makes a project owned by the user" do
    body = call_tool("create_project", { name: "Fresh", description: "d" })
    created = payload(body)
    project = Project.find(created["id"])
    assert_equal @user, project.owner
    assert_equal @company, project.company
  end

  test "create_project makes a private project when asked, and list_projects says so" do
    created = payload(call_tool("create_project", { name: "Sandbox", visibility: "private" }))

    assert_equal "private", created["visibility"]
    assert Project.find(created["id"]).visibility_private?
    listed = payload(call_tool("list_projects"))["projects"].find { |row| row["id"] == created["id"] }
    assert_equal "private", listed["visibility"]
  end

  test "update_project_settings changes who sees the project for its owner only" do
    assert_not error?(call_tool("update_project_settings", { project_id: @project.id, visibility: "company_owners" }))
    assert_equal "company_owners", @project.reload.visibility

    colleague_project = create(:project, company: @company, owner: create(:user, :employee, company: @company))
    body = call_tool("update_project_settings", { project_id: colleague_project.id, visibility: "company_owners" })

    assert error?(body)
    assert_match(/Only the project's owner/, body.dig("result", "content").map { |c| c["text"] }.join("\n"))
    assert_equal "company_admins", colleague_project.reload.visibility
  end

  # Attaching a repository is a plain project write, so a collaborator without
  # the company admin role manages them; only the read-only viewer is refused.
  test "a collaborator without the admin role can manage repositories" do
    integration = create(:integration, company: @company, project: @project, provider: :github,
                         status: :active, connected_by: @user)
    member = create(:user, company: @company)
    @project.add_collaborator(member)
    mtoken = member.regenerate_mcp_token!

    body = call_tool("create_repository",
                     { project_id: @project.id, full_name: "o/r", integration_id: integration.id },
                     token: mtoken)
    assert_not error?(body)
  end

  test "a read-only viewer cannot manage repositories" do
    viewer = create(:user, :viewer, company: @company, email: "client@external.com")
    @project.add_collaborator(viewer)
    vtoken = viewer.regenerate_mcp_token!

    body = call_tool("create_repository", { project_id: @project.id, full_name: "o/r" }, token: vtoken)
    assert error?(body)
    assert_match(/not allowed/i, body.dig("result", "content").map { |c| c["text"] }.join(" "))
  end
end
