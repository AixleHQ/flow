# frozen_string_literal: true

require "test_helper"

class PersonalMCPAgenciesTest < ActionDispatch::IntegrationTest
  setup do
    enable_agencies!
    @agency = create(:agency, name: "Northwind Partners")
    @alpha = create(:company, name: "Alpha")
    @beta = create(:company, name: "Beta")
    [ @alpha, @beta ].each { |company| create(:agency_attachment, agency: @agency, company: company) }
    @staff = create(:agency_membership, agency: @agency)
    @staff.assign_clients!([ @alpha.id ])
    @user = @staff.user
    @token = @user.regenerate_mcp_token!
  end

  def call(tool, args = {})
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: tool, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }
    body = response.parsed_body
    assert_not body.dig("result", "isError"), body.dig("result", "content")&.first&.dig("text")
    JSON.parse(body.dig("result", "content").first["text"])
  end

  test "list_agency_clients names every client and gives the company id only where the caller works" do
    agency = call("list_agency_clients")["agencies"].sole

    assert_equal "Northwind Partners", agency["name"]
    clients = agency["clients"].index_by { |client| client["name"] }
    assert_equal @alpha.id, clients["Alpha"]["company_id"]
    assert clients["Alpha"]["you_work_here"]
    assert_nil clients["Beta"]["company_id"]
  end

  test "list_attention lists what failed in the workspaces the caller is in" do
    project = create(:project, company: @alpha, owner: @user)
    create(:workflow_run, :failed, project: project, workflow: create(:workflow, scope: project, name: "Deploy"),
                                   user: @user)

    items = call("list_attention")["items"]

    assert_equal [ [ "failed_run", "Alpha", "Deploy failed" ] ],
                 items.map { |item| item.values_at("kind", "company_name", "title") }
  end
end
