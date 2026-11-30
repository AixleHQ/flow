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

  test "pages only looked at are not recorded" do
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

    get admin_operator_actions_path(search: "operator:#{@operator.id}")

    assert_response :success
    assert_includes response.body, "Changed user Ada Renamed"

    get admin_operator_action_path(change)

    assert_response :success
    assert_select "table.changed-fields tr", text: /name\s+"Ada Member"\s+"Ada Renamed"/
  end

  test "an operator's page links to what they did" do
    get admin_user_path(@operator)

    assert_select "a[href=?]", admin_operator_actions_path(search: "operator:#{@operator.id}"), text: "Show their actions"
  end
end
