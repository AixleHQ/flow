# frozen_string_literal: true

module AuthHelper
  TEST_PASSWORD = "TestPassword1!"

  # Controller tests: write directly into the session. A cookie carrying only a
  # user id is adopted into a session row on first use, but an adopted row has
  # no proof, and the company-entry gate reads proofs (AD-6) — so the helper
  # mints the row itself and proves the password provider by default. An
  # operator's session also proves the authentication codes /admin asks for.
  def sign_in(user, provider: IdentityProvider.password)
    user_session = UserSession.start!(user: user)
    Auth::SessionService.record_proof(user_session, provider)
    Auth::SessionService.record_proof(user_session, IdentityProvider.deployment!("totp")) if user.super_admin?
    session[:user_id] = user.id
    session[:user_session_id] = user_session.id
    user_session
  end

  def sign_out
    session[:user_id] = nil
    session.delete(:user_session_id)
  end

  # Integration tests: POST to the login form so the session cookie is set. An
  # operator signs in at their own door, with a code from their authenticator.
  def sign_in_as(user, password: TEST_PASSWORD)
    if user.super_admin?
      post admin_login_path, params: { email: user.email, password: password, code: current_totp_code(user) }
    else
      post login_path, params: { user: { email: user.email, password: password } }
    end
  end

  def current_totp_code(user)
    user.totp_secret && ROTP::TOTP.new(user.totp_secret).now
  end
end
