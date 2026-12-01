# frozen_string_literal: true

require "test_helper"

class Admin::OperatorsTest < ActionDispatch::IntegrationTest
  setup do
    @admin = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
    @other_operator = create(:user, :super_admin, name: "Other Operator", password: AuthHelper::TEST_PASSWORD)
    @member = create(:user, :admin, :onboarding_completed)
    sign_in_as(@admin)
  end

  test "operators are not listed and have no page" do
    get admin_users_path

    assert_response :success
    assert_includes response.body, @member.email
    refute_includes response.body, @other_operator.email

    get admin_user_path(@other_operator)
    assert_response :not_found
    get edit_admin_user_path(@other_operator)
    assert_response :not_found
  end

  test "/admin cannot change, sign out, impersonate or delete an operator" do
    patch admin_user_path(@other_operator), params: { user: { name: "Taken over", password: "a-new-password", password_confirmation: "a-new-password" } }
    assert_response :not_found
    post impersonate_admin_user_path(@other_operator)
    assert_response :not_found
    delete sign_out_everywhere_admin_user_path(@other_operator)
    assert_response :not_found
    delete admin_user_path(@other_operator)
    assert_response :not_found
    delete permanent_destroy_admin_user_path(@other_operator), params: { confirm_email: @other_operator.email }
    assert_response :not_found

    @other_operator.reload
    assert_equal "Other Operator", @other_operator.name
    assert @other_operator.authenticate(AuthHelper::TEST_PASSWORD)
    assert_not @other_operator.deleted?
  end

  test "nobody is made an operator in /admin" do
    get new_admin_user_path
    assert_select "input[name='user[super_admin]']", count: 0

    post admin_users_path, params: { user: { email: "new@example.com", name: "New", password: "password123",
                                             password_confirmation: "password123", super_admin: "1" } }
    patch admin_user_path(@member), params: { user: { super_admin: "1" } }

    refute_predicate User.find_by!(email: "new@example.com"), :super_admin?
    refute_predicate @member.reload, :super_admin?
  end

  test "a page naming an operator shows them without a link" do
    patch admin_user_path(@member), params: { user: { name: "Renamed" } }

    get admin_operator_action_path(OperatorAction.order(:id).last)

    assert_response :success
    assert_includes response.body, @admin.email
    assert_select "a[href=?]", admin_user_path(@admin), count: 0
  end

  test "stopping an impersonation returns to an admin session that still holds the codes" do
    post impersonate_admin_user_path(@member)

    post stop_impersonate_admin_user_path(@member)
    get admin_root_path

    assert_response :success
    assert Auth::OperatorTotp.proved?(UserSession.live.sole)
  end
end
