# frozen_string_literal: true

require "test_helper"

class Web::AdminSessionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @operator = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
  end

  test "an unsigned-in visit to the admin panel is sent to the admin sign-in" do
    get admin_root_path

    assert_redirected_to admin_login_path
  end

  test "new renders the admin sign-in page" do
    get admin_login_path

    assert_inertia_page "Auth/AdminLoginPage"
  end

  test "a super admin signs in with a password and a code and lands in the admin panel" do
    post admin_login_path, params: { email: @operator.email, password: AuthHelper::TEST_PASSWORD,
                                     code: current_totp_code(@operator) }

    assert_redirected_to admin_root_path
    follow_redirect!
    assert_response :success
    session_row = UserSession.live.sole
    assert_equal @operator, session_row.user
    assert_equal %w[password totp], session_row.proofs.map { |proof| proof.identity_provider.kind.to_s }.sort
  end

  test "the code may carry the space authenticator apps show in it" do
    code = current_totp_code(@operator)

    post admin_login_path, params: { email: @operator.email, password: AuthHelper::TEST_PASSWORD,
                                     code: "#{code[0, 3]} #{code[3, 3]}" }

    assert_redirected_to admin_root_path
  end

  test "the address may carry stray spaces" do
    post admin_login_path, params: { email: " #{@operator.email}  ", password: AuthHelper::TEST_PASSWORD,
                                     code: current_totp_code(@operator) }

    assert_redirected_to admin_root_path
  end

  test "an Inertia sign-in gets a full-page visit to the admin panel" do
    post admin_login_path, params: { email: @operator.email, password: AuthHelper::TEST_PASSWORD,
                                     code: current_totp_code(@operator) },
                           headers: { "X-Inertia" => "true" }

    assert_response :conflict
    assert_equal admin_root_path, response.headers["X-Inertia-Location"]
  end

  test "a super admin signs out and is sent back to the admin sign-in" do
    sign_in_as(@operator)

    delete logout_path

    assert_redirected_to admin_login_path
    assert_empty UserSession.live
    get admin_root_path
    assert_redirected_to admin_login_path
  end

  test "a super admin signing out mid-impersonation ends it and returns to the admin sign-in" do
    member = create(:user, :admin, :onboarding_completed)
    sign_in_as(@operator)
    post impersonate_admin_user_path(member)

    delete logout_path

    assert_redirected_to admin_login_path
    assert_empty UserSession.live
  end

  test "a wrong password is refused without a session" do
    post admin_login_path, params: { email: @operator.email, password: "wrong", code: current_totp_code(@operator) }

    assert_redirected_to admin_login_path
    assert_empty UserSession.live
  end

  test "the right password without the right code is refused without a session" do
    post admin_login_path, params: { email: @operator.email, password: AuthHelper::TEST_PASSWORD, code: "000000" }
    wrong_code = session["inertia_errors"]

    post admin_login_path, params: { email: @operator.email, password: AuthHelper::TEST_PASSWORD }
    no_code = session["inertia_errors"]

    assert_redirected_to admin_login_path
    assert_empty UserSession.live
    assert_equal({ "code" => "Email, password or code is incorrect" }, wrong_code.as_json)
    assert_equal wrong_code.as_json, no_code.as_json
  end

  test "an operator whose codes were never set up cannot sign in" do
    @operator.update!(encrypted_totp_secret: nil, totp_confirmed_at: nil)

    post admin_login_path, params: { email: @operator.email, password: AuthHelper::TEST_PASSWORD, code: "123456" }

    assert_redirected_to admin_login_path
    assert_empty UserSession.live
  end

  test "an ordinary account with the right password and code is refused exactly like a wrong password" do
    member = create(:user, :admin, :onboarding_completed, password: AuthHelper::TEST_PASSWORD)
    member.update!(totp_secret: ROTP::Base32.random, totp_confirmed_at: Time.current)

    post admin_login_path, params: { email: member.email, password: AuthHelper::TEST_PASSWORD,
                                     code: current_totp_code(member) }
    refused_member = session["inertia_errors"]

    post admin_login_path, params: { email: @operator.email, password: "wrong", code: current_totp_code(@operator) }
    refused_password = session["inertia_errors"]

    assert_redirected_to admin_login_path
    assert_empty UserSession.live
    assert_predicate refused_member, :present?
    assert_equal refused_password.as_json, refused_member.as_json
  end

  test "a session that proved only the password does not reach the admin panel" do
    post login_path, params: { user: { email: @operator.email, password: AuthHelper::TEST_PASSWORD } }

    get admin_root_path

    assert_redirected_to admin_login_path
  end
end
