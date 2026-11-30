# frozen_string_literal: true

require "test_helper"

class Admin::OperatorCodesTest < ActionDispatch::IntegrationTest
  setup do
    @admin = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
    @new_operator = create(:user, super_admin: true, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(@admin)
  end

  test "an operator without codes is shown as unable to sign in, with a way to set them up" do
    get admin_user_path(@new_operator)

    assert_response :success
    assert_includes response.body, "cannot sign in to /admin"
    assert_includes response.body, "Set up authentication codes"
  end

  test "setting up codes shows them once, then never again" do
    post totp_admin_user_path(@new_operator)

    assert_redirected_to totp_admin_user_path(@new_operator)
    follow_redirect!
    assert_response :success
    secret = @new_operator.reload.totp_secret
    assert_includes response.body, secret.scan(/.{1,4}/).join(" ")
    assert_includes response.body, "data:image/svg+xml;base64,"
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "totp_provisioned", Audit.where(auditable: @new_operator).sole.action

    get totp_admin_user_path(@new_operator)

    assert_redirected_to admin_user_path(@new_operator)
  end

  test "the operator signs in with the codes that were set up" do
    post totp_admin_user_path(@new_operator)
    delete logout_path

    sign_in_as(@new_operator.reload)
    get admin_root_path

    assert_response :success
  end

  test "a customer's codes are not set up from /admin" do
    member = create(:user, :admin, :onboarding_completed)

    post totp_admin_user_path(member)

    assert_redirected_to admin_user_path(member)
    refute_predicate member.reload, :totp_enabled?
    get totp_admin_user_path(member)
    assert_redirected_to admin_user_path(member)
  end

  test "stopping an impersonation returns to an admin session that still holds the codes" do
    member = create(:user, :admin, :onboarding_completed)
    post impersonate_admin_user_path(member)

    post stop_impersonate_admin_user_path(member)
    get admin_root_path

    assert_response :success
    assert Auth::OperatorTotp.proved?(UserSession.live.sole)
  end
end
