# frozen_string_literal: true

class Web::AdminSessionsController < Web::ApplicationController
  layout "inertia"

  # One answer for an unknown address, a wrong password, an account that is not an
  # operator and a wrong code, so this screen tells nobody which of them was right.
  REFUSAL = "Email, password or code is incorrect"

  skip_before_action :enforce_onboarding
  skip_before_action :enforce_workspace
  skip_before_action :enforce_company_auth_policy
  skip_before_action :enforce_legal_acceptance

  def new
    render inertia: "Auth/AdminLoginPage"
  end

  # AD-19: an operator signs in with a password and a code from the authenticator
  # app, both on this one form.
  def create
    form = UserSignInForm.new(params.permit(:email, :password), users: User.operators)
    user = form.user if form.valid?
    return refuse(form.email) unless user && code_matches?(user)

    user_session = sign_in(user, provider: Auth::LocalCredential.link!(user))
    Auth::SessionService.record_proof(user_session, totp_provider)
    # /admin is Administrate, not an Inertia page: a plain redirect would land
    # its HTML in Inertia's error modal.
    request.headers["X-Inertia"].present? ? inertia_location(admin_root_path) : redirect_to(admin_root_path)
    record_sign_in(user, user.email)
  end

  private

  def refuse(email)
    redirect_to(admin_login_path, inertia: { errors: { code: REFUSAL } })
    record_sign_in(nil, email)
  end

  # A refused attempt is kept under the address that was typed.
  def record_sign_in(operator, email)
    OperatorTrail.record(request:, endpoint: OperatorAction::SIGN_IN, status: response.status, operator:, email:)
  end

  def code_matches?(user)
    Auth::Registry.for(totp_provider).complete(user: user, code: params[:code].to_s.delete(" ")).present?
  end

  def totp_provider
    @totp_provider ||= IdentityProvider.deployment!("totp")
  end
end
