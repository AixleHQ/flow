# frozen_string_literal: true

require "test_helper"

class Web::SessionsControllerTest < ActionDispatch::IntegrationTest
  include OmniAuthHelper

  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
  end

  test "new renders login page when not signed in" do
    get login_path
    assert_inertia_page "Auth/LoginPage"
  end

  test "new redirects to projects when already signed in" do
    sign_in_as(@user)

    get login_path
    assert_response :redirect
  end

  # A session can outlive its memberships (revoked, pushed back to `invited`,
  # company deleted). The sign-in gates only run at sign-in, so #new has to break
  # the cycle itself: it used to send such a session to onboarding, whose
  # require_membership sent it straight back — ERR_TOO_MANY_REDIRECTS.
  test "new signs out and explains when a live session has no active membership" do
    sign_in_as(@user)
    @user.company_memberships.each { |m| m.update_columns(state: "revoked") }

    get login_path
    assert_redirected_to login_path(error: "no_workspace")

    # Signed out, so the next request renders the form instead of bouncing.
    get login_path
    assert_inertia_page "Auth/LoginPage"
  end

  test "onboarding does not bounce a membership-less session back to login" do
    sign_in_as(@user)
    @user.company_memberships.each { |m| m.update_columns(state: "revoked") }

    get onboarding_path
    assert_redirected_to login_path(error: "no_active_membership")

    # The loop was /onboarding → /login → /onboarding → … Now the chain
    # terminates: the login hop signs the dead session out, and the hop after
    # that renders the form.
    follow_redirect!
    assert_redirected_to login_path(error: "no_workspace")

    follow_redirect!
    assert_response :success
    assert_inertia_page "Auth/LoginPage"
  end

  test "create signs in and redirects on valid credentials" do
    post login_path, params: {
      user: { email: @user.email, password: AuthHelper::TEST_PASSWORD }
    }

    assert_response :redirect
  end

  test "create signs in when the address carries stray spaces" do
    post login_path, params: {
      user: { email: "  #{@user.email} ", password: AuthHelper::TEST_PASSWORD }
    }

    assert_response :redirect
    assert_equal @user, UserSession.live.sole.user
  end

  # A refusal stays on the step the password was typed on. Redirecting to /login
  # would land on the ADDRESS step and make the person retype what they had
  # already given.
  test "a refused password keeps the address and the workspace's methods on screen" do
    post login_path, params: {
      user: { email: @user.email, password: "wrong_password" }
    }

    assert_response :success
    assert_inertia_component "Auth/LoginPage"
    assert_equal "credentials", inertia.props[:step]
    assert_equal @user.email, inertia.props[:email]
    assert_includes inertia.props[:methods], "password"
    assert inertia.props[:errors].present?, "the refusal has to say something"
  end

  test "a refused password for an address no workspace claims stays on the password step" do
    post login_path, params: {
      user: { email: "nobody@unclaimed-#{SecureRandom.hex(3)}.test", password: "wrong_password" }
    }

    assert_response :success
    assert_equal "credentials", inertia.props[:step]
    assert_nil inertia.props[:companyName]
    assert inertia.props[:errors].present?, "the refusal has to say something"
  end

  test "a refused password for something that is not an address goes back to the start" do
    post login_path, params: { user: { email: "not-an-address", password: "wrong_password" } }

    assert_redirected_to login_path
  end

  # The invitation signs a member in by itself, so the first time they meet the
  # address step is after signing out. Their domain belongs to no workspace, and
  # that step used to send them to create one instead of asking for a password.
  test "a member invited from a domain no workspace claims signs back in with their password" do
    member = create(:user, :onboarding_completed, company: @company, membership_role: "viewer",
                           email: "guest@unclaimed-#{SecureRandom.hex(3)}.test", password: AuthHelper::TEST_PASSWORD)

    post login_identify_path, params: { email: member.email }

    assert_equal "credentials", inertia.props[:step]
    assert_includes inertia.props[:methods], "password"

    post login_path, params: { user: { email: member.email, password: AuthHelper::TEST_PASSWORD } }

    assert_redirected_to company_getting_started_path
    assert_equal member, UserSession.live.sole.user
  end

  test "destroy signs out and redirects to login" do
    sign_in_as(@user)

    delete logout_path
    assert_redirected_to login_path

    # Signing out drops the key the encrypted history entries were sealed with.
    follow_redirect!
    assert_includes response.body, '"clearHistory":true'
  end

  test "new echoes a valid email param for pre-filling (invitation flow) and drops junk" do
    get login_path(email: "invitee@client.test")
    assert_inertia_props email: "invitee@client.test"

    get login_path(email: "<script>not-an-email</script>")
    assert_inertia_props email: nil
  end

  # === Google OAuth callback (mocked via OmniAuth test mode) ===

  test "omniauth: fresh user in an auto-accept domain gets an active membership and signs in" do
    company = create(:company, :auto_accept, email_domain: "open-doors.io")

    with_mocked_google_auth(email: "new@open-doors.io") do
      get OmniAuthHelper::GOOGLE_CALLBACK_PATH
    end

    assert_redirected_to onboarding_path
    user = User.find_by!(email: "new@open-doors.io")
    membership = user.company_memberships.sole
    assert_equal company, membership.company
    assert membership.active?

    # Signed in: onboarding is reachable.
    get onboarding_path
    assert_response :success
  end

  test "omniauth: fresh user in an approval-required domain is gated and NOT signed in" do
    create(:company, email_domain: "gated-corp.io") # auto_accept_users: false

    with_mocked_google_auth(email: "new@gated-corp.io") do
      get OmniAuthHelper::GOOGLE_CALLBACK_PATH
    end

    assert_redirected_to login_path(error: "pending_approval")
    membership = User.find_by!(email: "new@gated-corp.io").company_memberships.sole
    assert membership.invited?
    follow_redirect!
    assert_inertia_props do |props|
      assert_equal [ membership.company.branded_name ], props.dig(:workspaceStanding, :requests)
    end

    # No session was established.
    get "/company/projects"
    assert_redirected_to login_path
  end

  test "omniauth: fresh user with an unknown domain is rejected with no_workspace" do
    assert_no_difference "User.count" do
      with_mocked_google_auth(email: "solo@nowhere-known.dev") do
        get OmniAuthHelper::GOOGLE_CALLBACK_PATH
      end
    end

    assert_redirected_to login_path(error: "no_workspace")
  end

  def strict_corp
    company = create(:company, :auto_accept, name: "Strict Corp", email_domain: "strict-corp.test")
    CompanyAuthPolicy.find_by!(company: company, identity_provider: IdentityProvider.deployment!("microsoft"))
                     .update!(enabled: false)
    company
  end

  def sign_in_with_microsoft_at_strict_corp
    with_mocked_microsoft_auth(email: "new@strict-corp.test", upn: "new@strict-corp.test") do
      get OmniAuthHelper::MICROSOFT_CALLBACK_PATH
    end
  end

  # A verified domain that auto-accepts people, in a company that does not take
  # Microsoft. Auto-join declining is the security rule; this is about what the
  # person is told, which used to be "pending approval" when nothing was pending.
  test "omniauth: a sign-in the domain's workspace does not accept is told the way in, and gets no session" do
    strict_corp

    sign_in_with_microsoft_at_strict_corp

    assert_redirected_to login_path(error: "domain_has_workspace")
    user = User.find_by!(email: "new@strict-corp.test")
    assert_empty user.company_memberships
    refute UserSession.live.exists?(user: user)

    follow_redirect!
    assert_inertia_props do |props|
      assert_equal "Strict Corp", props.dig(:claimedDomain, :workspaceName)
      assert_equal [ "Google" ], props.dig(:claimedDomain, :joinMethods)
    end

    # The details travel in the flash, so a link to the same screen names nobody.
    get login_path(error: "domain_has_workspace")
    assert_inertia_props { |props| assert_nil props[:claimedDomain] }
  end

  # Where anyone may sign a company up, the same person used to be signed in and
  # handed the signup form, which could only refuse the domain — silently.
  test "omniauth: where signup is open, a claimed domain is not sent to the signup form" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    Settings.stubs(:registration).returns(Hashie::Mash.new(enabled: true))
    strict_corp

    sign_in_with_microsoft_at_strict_corp

    assert_redirected_to login_path(error: "domain_has_workspace")
    refute UserSession.live.exists?(user: User.find_by!(email: "new@strict-corp.test"))
  end

  test "omniauth: an existing member is signed in without any new membership" do
    membership_count = -> { @user.company_memberships.count }

    assert_no_difference membership_count do
      with_mocked_google_auth(email: @user.email, name: @user.name) do
        get OmniAuthHelper::GOOGLE_CALLBACK_PATH
      end
    end

    assert_redirected_to onboarding_path
    get company_projects_path
    assert_response :success
  end

  test "failure redirects to login with error" do
    get auth_failure_path(message: "invalid_credentials")
    assert_redirected_to login_path(error: "invalid_credentials")
  end

  test "omniauth with unrecognized domain redirects to login with no_workspace error and creates no user" do
    unknown_domain = "unknowndomain#{SecureRandom.hex(4)}.xyz"
    unknown_email = "test@#{unknown_domain}"

    # No company exists with this domain — Auth::IdentityResolver raises NoWorkspaceError
    assert_nil Company.find_by(email_domain: unknown_domain)

    auth_hash = OmniAuth::AuthHash.new(
      provider: "google_oauth2",
      uid: "google-uid-unknown",
      info: { email: unknown_email, name: "Ghost User" }
    )

    assert_no_difference "User.count" do
      get auth_callback_path(provider: "google_oauth2"),
        env: { "omniauth.auth" => auth_hash }
    end

    assert_redirected_to login_path(error: "no_workspace")
    assert_nil User.find_by(email: unknown_email)
  end

  test "inertia visit by a super admin is sent to the admin panel with a full-page visit" do
    super_admin = create(:user, :super_admin, :onboarding_completed, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(super_admin)

    # /admin is Administrate (server-rendered, not an Inertia screen). During an
    # Inertia XHR we must reply 409 + X-Inertia-Location so the client performs a
    # full-page visit. A plain redirect_to would return non-Inertia HTML, which
    # Inertia dumps into its error modal (admin page in a box over a dark backdrop).
    get "/company/projects", headers: { "X-Inertia" => "true" }

    assert_response :conflict
    assert_equal admin_root_path, response.headers["X-Inertia-Location"]
  end

  test "full page visit by a super admin is redirected to the admin panel" do
    super_admin = create(:user, :super_admin, :onboarding_completed, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(super_admin)

    get "/company/projects"

    assert_redirected_to admin_root_path
  end
  # === active-membership gate on password login ===
  # enforce_onboarding (Web::ApplicationController) runs BEFORE
  # require_active_membership! (Web::Company::ApplicationController), so a
  # membership-less user that reaches sign_in would be walked through the whole
  # onboarding flow and only then signed out. The gate has to be at login.

  test "create refuses a user whose only membership is still invited (approval pending)" do
    company = create(:company, auto_accept_users: false)
    invitee = create(:user, :employee, :onboarding_completed, company: company,
                                       membership_state: "invited",
                                       password: AuthHelper::TEST_PASSWORD)

    post login_path, params: { user: { email: invitee.email, password: AuthHelper::TEST_PASSWORD } }

    assert_redirected_to login_path(error: "pending_approval")
    # Not signed in: the next request must not be treated as authenticated.
    get onboarding_path
    assert_redirected_to login_path
  end

  # An invitation is accepted from its email, not approved by an administrator,
  # so the refusal says which workspace sent it.
  test "create names the workspace whose invitation is still unaccepted" do
    company = create(:company, name: "Northwind Traders")
    invitee = create(:user, password: AuthHelper::TEST_PASSWORD)
    create(:company_membership, :invited, user: invitee, company: company, invited_by: create(:user))

    post login_path, params: { user: { email: invitee.email, password: AuthHelper::TEST_PASSWORD } }
    follow_redirect!

    assert_inertia_props do |props|
      invitation = props.dig(:workspaceStanding, :invitations).sole
      assert_equal "Northwind Traders", invitation[:workspace]
      assert_equal false, invitation[:expired] # rubocop:disable Minitest/RefuteFalse
    end
  end

  test "a wrong password learns nothing about the address's workspaces" do
    invitee = create(:user, password: AuthHelper::TEST_PASSWORD)
    create(:company_membership, :invited, user: invitee, invited_by: create(:user))

    post login_path, params: { user: { email: invitee.email, password: "not-the-password" } }

    assert_nil flash[:workspace_standing]
  end

  test "create refuses a user whose memberships were all revoked" do
    revoked = create(:user, :employee, :onboarding_completed, company: @company,
                                       password: AuthHelper::TEST_PASSWORD)
    revoked.company_memberships.each { |m| m.update!(state: "revoked") }

    post login_path, params: { user: { email: revoked.email, password: AuthHelper::TEST_PASSWORD } }

    assert_redirected_to login_path(error: "pending_approval")
  end

  test "a member whose only workspace is pending deletion is told so at sign-in, with whom to write to" do
    @company.update!(name: "Closing Co")
    @company.schedule_deletion
    @company.save!

    post login_path, params: { user: { email: @user.email, password: AuthHelper::TEST_PASSWORD } }

    assert_redirected_to login_path(error: "pending_approval")
    follow_redirect!
    assert_inertia_props do |props|
      assert_equal [ "Closing Co" ], props.dig(:workspaceStanding, :pendingDeletion)
      assert_equal Settings.support_email, props.dig(:workspaceStanding, :supportEmail)
    end
  end

  test "a signed-in member is let go once their workspace is marked for deletion" do
    sign_in_as(@user)
    @company.schedule_deletion
    @company.save!

    get company_projects_path

    assert_redirected_to login_path(error: "pending_approval")
    get company_projects_path
    assert_redirected_to login_path
  end

  test "an operator's right password is refused at /login like an address that does not exist" do
    operator = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
    nobody = "nobody@#{operator.email.split('@').last}"

    post login_path, params: { user: { email: nobody, password: AuthHelper::TEST_PASSWORD } }
    unknown = inertia.props.slice(:step, :companyName, :methods, :errors)
    post login_path, params: { user: { email: operator.email, password: AuthHelper::TEST_PASSWORD } }

    assert_response :success
    assert_equal "credentials", inertia.props[:step]
    assert_equal unknown, inertia.props.slice(:step, :companyName, :methods, :errors)
    assert_empty UserSession.where(user: operator)
  end

  test "create accepts a parked invitation before the membership gate runs" do
    company = create(:company)
    invitee = create(:user, :employee, :onboarding_completed, company: company,
                                       membership_state: "invited",
                                       password: AuthHelper::TEST_PASSWORD)
    membership = invitee.company_memberships.sole

    # Visiting the invitation link parks the token in the session.
    get invitation_path(membership.generate_token_for(:invitation))
    post login_path, params: { user: { email: invitee.email, password: AuthHelper::TEST_PASSWORD } }

    # Accepting flipped the membership active, so the gate must NOT fire.
    assert membership.reload.active?
    assert_not_equal login_path(error: "pending_approval"), response.location
  end
end
