# frozen_string_literal: true

require "test_helper"

# Personal MCP: the Azure roles a workflow or a step can attach, and attaching one.
class PersonalMCPAzureTest < ActionDispatch::IntegrationTest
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

  test "lists the integration's roles with the ids a step attaches and the subject each one trusts" do
    integration = create(:integration, :cloud_access, company: @company, project: @project)
    role = create(:azure_role, integration: integration, name: "ops")

    result = payload(call_tool("list_azure_roles", { project_id: @project.id }))

    assert result["connected"]
    assert_equal OidcIssuer.integration_url(integration), result["issuer_url"]
    assert_equal [ { "id" => role.id, "name" => "ops", "kind" => "app_registration", "tenant_id" => role.tenant_id,
                     "client_id" => role.client_id, "subscription_id" => nil, "subject" => "azure-role:#{role.id}",
                     "allow_drafts" => false, "token_lifetime_seconds" => 3600 } ], result["roles"]
  end

  test "a step and a workflow take roles by id, and the get tools show them" do
    role = create(:azure_role, integration: create(:integration, :cloud_access, company: @company, project: @project))
    workflow = create(:workflow, scope: @project)
    step = create(:step, workflow: workflow)

    call_tool("update_workflow_step", { project_id: @project.id, workflow_id: workflow.id, step_id: step.id,
                                        azure_role_ids: [ role.id ] })
    call_tool("update_workflow", { project_id: @project.id, workflow_id: workflow.id,
                                   base_azure_role_ids: [ role.id ] })

    step_result = payload(call_tool("get_workflow_step", { project_id: @project.id, workflow_id: workflow.id,
                                                           step_id: step.id }))
    workflow_result = payload(call_tool("get_workflow", { project_id: @project.id, workflow_id: workflow.id }))

    assert_equal [ role.id ], step_result["azure_role_ids"]
    assert_equal [ role.id ], workflow_result["base_azure_role_ids"]
  end

  test "a project the caller cannot reach is refused" do
    other_company = create(:company)
    other = create(:project, company: other_company, owner: create(:user, company: other_company))

    body = call_tool("list_azure_roles", { project_id: other.id })

    assert body.dig("result", "isError")
  end
end
