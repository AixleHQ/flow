# frozen_string_literal: true

require "test_helper"

class PersonalMCPMyNotificationsTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user, name: "Web")
    @token = @user.regenerate_mcp_token!
  end

  def payload(args = {})
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call",
                   params: { name: "list_my_notifications", arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json",
                    "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }
    body = response.parsed_body
    assert_not body.dig("result", "isError"), body.dig("result", "content")&.first&.dig("text")
    JSON.parse(body.dig("result", "content").first["text"])
  end

  test "lists the caller's notifications newest first, as the Inbox words them, without reading them" do
    older = create(:notification, user: @user, company: @company, project: @project, last_occurred_at: 1.hour.ago)
    waiting = create(:notification, user: @user, company: @company, project: @project, kind: "run.paused_on_login",
                                    params: { "run_id" => 7, "workflow_name" => "Deploy", "project_name" => "Web" })
    create(:notification, user: create(:user, company: @company), company: @company)

    result = payload

    assert_equal 2, result["total"]
    assert_equal [ waiting.id, older.id ], result["notifications"].pluck("id")
    first = result["notifications"].first
    assert_equal "Run #7 of Deploy is paused: the agent can't sign in", first["text"]
    assert first["needs_action"]
    assert first["unread"]
    assert_match %r{/company/#{@company.slug}/projects/#{@project.id}/workflow_runs/7\z}, first["url"]
    assert older.reload.unread?
  end

  test "lists a release announcement, which belongs to no workspace, with what changed" do
    create(:notification, :release, user: @user)

    row = payload["notifications"].sole

    assert_equal "What's new in Aixle Flow 1.30.0", row["text"]
    assert_not row.key?("company")
    assert_equal "Integrations", row["highlights"].first["area"]
    assert_match %r{/changelog#v1\.30\.0\z}, row["url"]
  end

  test "narrows to unread or to what still needs the caller, and pages" do
    create(:notification, :read, user: @user, company: @company)
    unread = create(:notification, user: @user, company: @company, last_occurred_at: 1.minute.ago)
    waiting = create(:notification, user: @user, company: @company, kind: "agent_credential.needs_login",
                                    params: { "agent_name" => "Codex" })

    assert_equal [ waiting.id, unread.id ], payload("unread_only" => true)["notifications"].pluck("id")
    assert_equal [ waiting.id ], payload("needs_action" => true)["notifications"].pluck("id")
    page = payload("limit" => 1, "offset" => 1)
    assert_equal 3, page["total"]
    assert page["has_more"]
  end
end
