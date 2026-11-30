# frozen_string_literal: true

require "test_helper"

class Admin::OperatorActionsTest < ActionDispatch::IntegrationTest
  setup do
    @operator = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
    @member = create(:user, :employee, :onboarding_completed, name: "Ada Member", password: AuthHelper::TEST_PASSWORD)
    sign_in_as(@operator)
  end

  def last_action = OperatorAction.order(:id).last

  test "a change records who changed what, the fields it changed, and never the password" do
    patch admin_user_path(@member), params: {
      user: { name: "Ada Renamed", password: "a-new-password-1", password_confirmation: "a-new-password-1" }
    }

    action = last_action
    assert_equal @operator, action.operator
    assert_equal @operator.email, action.operator_email
    assert_equal [ "admin/users#update", "PATCH", "/admin/users/#{@member.id}", 303 ],
                 [ action.endpoint, action.http_method, action.path, action.status ]
    assert_equal [ "User", @member.id.to_s ], [ action.subject_type, action.subject_id ]
    assert_equal [ "Ada Member", "Ada Renamed" ], action.record_changes["name"]
    assert_equal "[FILTERED]", action.record_changes["password_digest"]
    assert_equal "[FILTERED]", action.record_changes["password_changed_at"]
    assert_equal "[FILTERED]", action.request_params.dig("user", "password")
    assert_not_includes action.attributes.to_json, "a-new-password-1"
    assert_match(/\AChanged user Ada Renamed .*: name, password_digest, and password_changed_at\z/, action.summary)
  end

  test "opening a customer's session and its log, and downloading the log, is recorded under the company" do
    session = create(:terminal_session, user: @member)
    log = create(:session_log, :with_file, terminal_session: session)

    get admin_terminal_sessions_path
    get admin_terminal_session_path(session)
    get admin_session_log_path(log)
    get download_admin_session_log_path(log, file: "file")

    assert_redirected_to log.file.url
    actions = OperatorAction.where.not(endpoint: OperatorAction::SIGN_IN).order(:id)
    assert_equal %w[admin/terminal_sessions#index admin/terminal_sessions#show admin/session_logs#show admin/session_logs#download],
                 actions.map(&:endpoint)
    assert_equal [ nil, session.company_id, session.company_id, session.company_id ], actions.map(&:company_id)
    assert_equal [ "SessionLog", log.id.to_s ], [ actions.last.subject_type, actions.last.subject_id ]
    assert_match(/\ADownloaded session log /, actions.last.summary)
  end

  test "a stored file opens through a recorded download; the page holds no storage link" do
    result = build(:tool_result, :completed, terminal_session: create(:terminal_session, user: @member))
    result.stdout = ToolResultUploader.upload(StringIO.new("tool output"), :store)
    result.save!

    get admin_tool_result_path(result)

    assert_select "a[href=?][data-turbo=false]", download_admin_tool_result_path(result, file: "stdout")
    assert_not_includes response.body, result.stdout.url

    get download_admin_tool_result_path(result, file: "stdout")

    assert_redirected_to result.stdout.url
    assert_equal [ "admin/tool_results#download", result.terminal_session.company_id ],
                 [ last_action.endpoint, last_action.company_id ]
    assert_equal "Downloaded stdout of tool result #{result.execution_id} (completed)", last_action.summary
  end

  test "a download serves only the page's own files" do
    result = create(:tool_result)

    get download_admin_tool_result_path(result, file: "destroy")
    assert_response :not_found

    get download_admin_tool_result_path(result, file: "stderr")
    assert_response :not_found
  end

  test "other pages only looked at are not recorded" do
    recorded = OperatorAction.count

    get admin_users_path(search: "acme")
    get admin_user_path(@member)
    get edit_admin_user_path(@member)

    assert_equal recorded, OperatorAction.count
  end

  test "a change to a record that does not exist is recorded with its status" do
    patch admin_user_path(id: 0), params: { user: { name: "Nobody" } }

    assert_equal [ "admin/users#update", 404 ], [ last_action.endpoint, last_action.status ]
  end

  test "an action on a company's record or person is filed under that company" do
    company = @member.company_memberships.sole.company

    patch admin_company_path(company), params: { company: { display_name: "Renamed" } }
    post impersonate_admin_user_path(@member)

    assert_equal [ company.id, company.id ], OperatorAction.order(:id).last(2).map(&:company_id)
  end

  test "the trail filters by operator, company, day and text, and the form keeps what was chosen" do
    company = @member.company_memberships.sole.company
    travel_to Time.utc(2026, 11, 2, 12) do
      patch admin_company_path(company), params: { company: { display_name: "Earlier" } }
    end
    patch admin_company_path(company), params: { company: { display_name: "Later" } }
    patch admin_user_path(@operator), params: { user: { name: "Not a company record" } }

    get admin_operator_actions_path(company_id: company.id, from: Date.current.iso8601)

    assert_equal [ "Changed company #{company.name}: display_name" ], css_select("table tbody tr td:nth-child(3)").map { _1.text.strip }
    assert_select "select[name=company_id] option[selected][value=?]", company.id.to_s
    assert_select "input[name=from][value=?]", Date.current.iso8601

    get admin_operator_actions_path(to: "2026-11-02")
    assert_equal 1, css_select("table tbody tr").size

    get admin_operator_actions_path(operator_id: @operator.id, search: "Not a company")
    assert_equal 1, css_select("table tbody tr").size

    get admin_operator_actions_path(company_id: company.id, to: "2026-11-01")
    assert_select "p", text: "No operator actions match these filters."
  end

  test "refused sign-ins have a filter of their own" do
    delete logout_path
    post admin_login_path, params: { email: "intruder@example.test", password: "a-guess", code: "123456" }
    sign_in_as(@operator)

    get admin_operator_actions_path(operator_id: "none")

    assert_equal [ "Sign-in refused" ], css_select("table tbody tr td:nth-child(3)").map { _1.text.strip }
  end

  test "what an operator does in the app while impersonating is not recorded; the impersonation is" do
    post impersonate_admin_user_path(@member)
    recorded = OperatorAction.count

    get company_projects_path
    patch profile_path, params: { user: { name: "Changed while impersonating" } }

    assert_equal recorded, OperatorAction.count
    assert_equal [ "admin/users#impersonate", @member.id.to_s ], [ last_action.endpoint, last_action.subject_id ]
  end

  test "a request /admin turns away is not recorded" do
    delete logout_path
    recorded = OperatorAction.count

    post impersonate_admin_user_path(@member)

    assert_redirected_to admin_login_path
    assert_equal recorded, OperatorAction.count
  end

  test "sign-ins are recorded, a refused one under the address that was typed" do
    signed_in = OperatorAction.order(:id).first
    assert_equal [ @operator, "Signed in" ], [ signed_in.operator, signed_in.summary ]
    delete logout_path

    post admin_login_path, params: { email: "intruder@example.test", password: "a-guess", code: "123456" }

    refused = last_action
    assert_nil refused.operator
    assert_equal [ "intruder@example.test", "Sign-in refused" ], [ refused.operator_email, refused.summary ]
    assert_equal "[FILTERED]", refused.request_params["password"]
    assert_equal "[FILTERED]", refused.request_params["code"]
  end

  test "the trail lists one operator's actions, and a change's page shows each field's old and new value" do
    patch admin_user_path(@member), params: { user: { name: "Ada Renamed" } }
    change = last_action

    get admin_operator_actions_path(operator_id: @operator.id)

    assert_response :success
    assert_includes response.body, "Changed user Ada Renamed"

    get admin_operator_action_path(change)

    assert_response :success
    assert_select "table.changed-fields tr", text: /name\s+"Ada Member"\s+"Ada Renamed"/
  end

  test "a company's page links to what operators did with its records" do
    company = @member.company_memberships.sole.company

    get admin_company_path(company)

    assert_select "a[href=?]", admin_operator_actions_path(company_id: company.id), text: "Operator actions"
  end

  test "an operator's page links to what they did" do
    get admin_user_path(@operator)

    assert_select "a[href=?]", admin_operator_actions_path(operator_id: @operator.id), text: "Show their actions"
  end
end
