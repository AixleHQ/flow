# frozen_string_literal: true

require "test_helper"

# Personal MCP: the Google roles a workflow or a step can attach, and attaching one.
class PersonalMCPGoogleTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :admin, company: create(:company))
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    @token = @user.regenerate_mcp_token!
  end

  def call_tool(name, args = {})
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }
    response.parsed_body
  end

  def payload(body) = JSON.parse(body.dig("result", "content").first["text"])

  test "lists the integration's roles with the ids a step attaches" do
    integration = create(:integration, :cloud_access, company: @company, project: @project)
    role = create(:google_role, integration: integration, name: "reports")

    result = payload(call_tool("list_google_roles", { project_id: @project.id }))

    assert result["connected"]
    assert_equal OidcIssuer.integration_url(integration), result["issuer_url"]
    assert_equal [ { "id" => role.id, "name" => "reports", "kind" => "service_account",
                     "account_email" => role.service_account_email, "scopes" => role.scopes,
                     "token_lifetime_seconds" => 3600 } ], result["roles"]
  end

  test "a step takes the role by id, and get_workflow_step shows it" do
    role = create(:google_role, integration: create(:integration, :cloud_access, company: @company, project: @project))
    workflow = create(:workflow, scope: @project)
    step = create(:step, workflow: workflow)

    call_tool("update_workflow_step", { project_id: @project.id, workflow_id: workflow.id, step_id: step.id,
                                        google_role_ids: [ role.id ] })
    result = payload(call_tool("get_workflow_step", { project_id: @project.id, workflow_id: workflow.id,
                                                      step_id: step.id }))

    assert_equal [ role.id ], result["google_role_ids"]
  end

  test "a project the caller cannot reach is refused" do
    other_company = create(:company)
    other = create(:project, company: other_company, owner: create(:user, company: other_company))

    body = call_tool("list_google_roles", { project_id: other.id })

    assert body.dig("result", "isError")
  end
end
