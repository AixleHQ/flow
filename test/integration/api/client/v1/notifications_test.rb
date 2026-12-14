# frozen_string_literal: true

require "test_helper"

# The Inbox an app shows: the companies its sign-in reaches plus what belongs to
# no company, paged back by cursor, read, unread and archived as on the web.
class Api::Client::V1::NotificationsTest < ActionDispatch::IntegrationTest
  include ActionCable::TestHelper

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user, name: "Web")
    @token = MCPAuthToken.issue!(create(:mcp_auth_grant, user: @user), "access")
  end

  def headers = { "Authorization" => "Bearer #{@token}" }

  def inbox(**query)
    get api_client_v1_notifications_path(query), headers: headers
    response.parsed_body
  end

  def change(notification, **body)
    patch api_client_v1_notification_path(notification), params: body, headers: headers, as: :json
    response.parsed_body
  end

  test "lists the Inbox newest first, as the Inbox words it, with its counts" do
    older = create(:notification, :read, user: @user, company: @company, project: @project,
                                         last_occurred_at: 1.hour.ago)
    waiting = create(:notification, user: @user, company: @company, project: @project, kind: "run.paused_on_login",
                                    params: { "run_id" => 7, "workflow_name" => "Deploy", "project_name" => "Web" })
    release = create(:notification, :release, user: @user, last_occurred_at: 2.hours.ago)
    create(:notification, user: create(:user, company: @company), company: @company)

    body = inbox

    assert_response :ok
    assert_equal [ waiting.id, older.id, release.id ], body["data"].pluck("id")
    item = body["data"].first
    assert_equal "Run #7 of Deploy is paused: the agent can't sign in", item["text"]
    assert_equal({ "unread" => true, "needs_action" => true, "archived" => false },
                 item.slice("unread", "needs_action", "archived"))
    assert_equal({ "id" => @company.id, "name" => @company.name }, item["company"])
    assert_equal({ "id" => @project.id, "name" => "Web" }, item["project"])
    assert_equal({ "id" => 7, "workflow" => "Deploy" }, item["run"])
    assert_equal waiting.last_occurred_at.utc.iso8601(3), item["occurred_at"]
    assert_match %r{/company/#{@company.slug}/projects/#{@project.id}/workflow_runs/7\z}, item["url"]
    assert_nil body["data"].last["company"]
    assert_equal({ "unread" => 2, "needs_action" => 1, "next_cursor" => nil }, body["meta"])
  end

  test "leaves out the items of a company the sign-in does not reach, in the list and in the counts" do
    sso_company = create(:company)
    create(:company_membership, user: @user, company: sso_company)
    CompanyAuthPolicy.where(company: sso_company).update_all(enabled: false)
    create(:company_auth_policy, company: sso_company, enabled: true,
                                 identity_provider: create(:identity_provider, company: sso_company, kind: "oidc"))
    hidden = create(:notification, user: @user, company: sso_company)
    shown = create(:notification, user: @user, company: @company)

    body = inbox

    assert_equal [ shown.id ], body["data"].pluck("id")
    assert_equal 1, body.dig("meta", "unread")

    change(hidden, read: true)
    assert_response :not_found
    assert hidden.reload.unread?
  end

  test "narrows to unread or to what still needs the person, and refuses an unknown filter" do
    create(:notification, :read, user: @user, company: @company)
    unread = create(:notification, user: @user, company: @company, last_occurred_at: 1.minute.ago)
    waiting = create(:notification, user: @user, company: @company, kind: "agent_credential.needs_login",
                                    params: { "agent_name" => "Codex" })

    assert_equal [ waiting.id, unread.id ], inbox(filter: "unread")["data"].pluck("id")
    assert_equal [ waiting.id ], inbox(filter: "needs_action")["data"].pluck("id")

    assert_equal "invalid_filter", inbox(filter: "everything")["error"]
    assert_response :bad_request
  end

  test "pages back with the cursor the previous page gave" do
    newest = create(:notification, user: @user, company: @company, last_occurred_at: 1.minute.ago)
    same_time = 2.minutes.ago
    lower_id = create(:notification, user: @user, company: @company, last_occurred_at: same_time)
    higher_id = create(:notification, user: @user, company: @company, last_occurred_at: same_time)

    first = inbox(limit: 2)
    assert_equal [ newest.id, higher_id.id ], first["data"].pluck("id")

    second = inbox(limit: 2, before: first.dig("meta", "next_cursor"))
    assert_equal [ lower_id.id ], second["data"].pluck("id")
    assert_nil second.dig("meta", "next_cursor")

    assert_equal "invalid_cursor", inbox(before: "not-a-cursor")["error"]
    assert_response :bad_request
  end

  test "marks an item read and unread, archives it, and tells the person's other screens" do
    notification = create(:notification, user: @user, company: @company)
    stream = InertiaCable::Streams::StreamName.stream_name_from(Notifications.stream_for(@user))

    assert_broadcasts(stream, 1) { change(notification, read: true) }
    assert_response :ok
    assert_equal false, response.parsed_body.dig("data", "unread") # rubocop:disable Minitest/RefuteFalse
    assert_not notification.reload.unread?

    change(notification, read: false)
    assert notification.reload.unread?

    body = change(notification, archived: true)
    assert body.dig("data", "archived")
    assert_not notification.reload.unread?
    assert_empty inbox["data"]
  end

  test "refuses a change it cannot make" do
    notification = create(:notification, user: @user, company: @company)

    assert_equal "nothing_to_change", change(notification)["error"]
    assert_response :unprocessable_entity
    assert_equal "cannot_unarchive", change(notification, archived: false)["error"]
    assert_response :unprocessable_entity
    assert_equal "invalid_read", change(notification, read: "yes")["error"]
    assert_response :bad_request
  end

  test "an older item cannot be marked unread while a newer one about the same thing is" do
    group = { kind: "run.failed.mine", group_key: "run.failed.mine:workflow:1" }
    older = create(:notification, :read, user: @user, company: @company, **group, last_occurred_at: 1.hour.ago)
    create(:notification, user: @user, company: @company, **group)

    assert_equal "newer_unread", change(older, read: false)["error"]
    assert_response :conflict
  end
end
