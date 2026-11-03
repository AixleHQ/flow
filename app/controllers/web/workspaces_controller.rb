# frozen_string_literal: true

# Signing a company up for yourself. Only where we host and invoice: a
# self-hosted operator creates companies from the admin, and a Marketplace
# installation belongs to the customer who bought it — in neither does a stranger
# get to conjure a workspace.
#
# Two ways in, one form. Someone already signed in has an address we did not take
# their word for, so their answers are written straight away. A stranger's are
# not written at all: they go out in a signed link to the address they typed, and
# opening it is the proof (#confirm).
class Web::WorkspacesController < Web::ApplicationController
  layout "inertia"

  EMAIL_SIGNUP_UNAVAILABLE =
    "This installation does not accept emailed sign-in links, so sign in first and the form will be waiting."

  skip_before_action :enforce_onboarding
  skip_before_action :enforce_workspace
  before_action :require_self_serve_signup
  before_action :refuse_operator

  # Anyone may make us send mail to an address of their choosing here, which is
  # a spam gun if left open. Inert in test, where the cache is a null store.
  rate_limit to: 10, within: 1.hour, only: :create, by: -> { request.remote_ip }, if: -> { !signed_in? },
             with: -> { refuse(base: "Too many attempts. Try again in an hour.") }

  # `new` says whether a typed domain has a workspace, so repeated with a
  # different address each time it is a probe, and a Marketplace subscription
  # costs nothing to take out. Generous, because a buyer who mistypes and tries
  # again is the ordinary case.
  rate_limit to: 30, within: 1.hour, only: :new, by: -> { request.remote_ip }, if: -> { !signed_in? },
             with: -> { redirect_to login_path(error: "too_many_attempts") }

  def new
    render inertia: "Workspaces/NewPage", props: props
  end

  def create
    form = WorkspaceOnboardingForm.new(
      user: current_user, marketplace_license: marketplace_license, **workspace_params.to_h.symbolize_keys
    )
    return refuse_signup(form) unless form.valid?

    return refuse(base: EMAIL_SIGNUP_UNAVAILABLE) unless signed_in? || emailed_proof_accepted?

    signed_in? ? create_now(form) : send_confirmation(form)
  end

  # The other half of a stranger's signup. The link carries the answers, so
  # nothing was reserved in the meantime and a link never opened leaves nothing
  # behind.
  def confirm
    return refuse(base: EMAIL_SIGNUP_UNAVAILABLE) unless emailed_proof_accepted?

    answers = ticket_answers
    return refuse(base: "That link has expired. Fill the form in again and we will send a new one.") if answers.nil?

    form = WorkspaceOnboardingForm.new(marketplace_license: marketplace_license,
                                       **answers.except(:marketplace_license_id, :acceptance, :analytics, :issued_at))
    existing = User.find_by(email: form.email)
    # An account that cannot hold a session would own a workspace nobody can open.
    return refuse(base: "That account cannot create a workspace.") if existing && !existing.authenticatable?

    owner = form.owner_for(existing)
    return refuse(**form.errors.to_hash(true)) unless form.save(owner, acceptance: answers[:acceptance])

    # Opening a link sent to that address is the magic-link proof, and recording
    # it is what makes the session one the new company's policy accepts. Without
    # it the person lands on step-up holding no credential to step up with.
    sign_in(owner, provider: IdentityProvider.deployment!("magic_link"))
    forget_marketplace_license
    report_confirmed_signup(owner, form.company, answers)
    open_new_workspace(form.company)
  end

  private

  # Signing a stranger up rests entirely on the emailed link, so an installation
  # that does not accept emailed links cannot offer this at all.
  def emailed_proof_accepted?
    Auth::PolicyResolver.deployment_allowlist_kinds.include?("magic_link")
  end

  def create_now(form)
    return refuse(**form.errors.to_hash(true)) unless form.save(current_user, acceptance: acceptance_given(form))

    forget_marketplace_license
    adopt_analytics_choice(current_user, analytics_answers)
    Analytics.capture("workspace_created", user: current_user, company: form.company,
                                           props: { auth_method: signed_in_with })
    open_new_workspace(form.company)
  end

  # Its creator may already belong to other workspaces, and onboarding opens
  # whichever one the session last had.
  def open_new_workspace(company)
    session[:current_company_id] = company.id
    redirect_to onboarding_path, notice: "#{company.name} is ready"
  end

  # The first way this session proved who it is: what a signed-in person
  # signed up with.
  def signed_in_with
    IdentityProvider.where(id: current_user_session&.proved_provider_ids).pick(:kind)
  end

  # The choice the signup page asked for, made before there was an account.
  def adopt_analytics_choice(user, analytics)
    choice = analytics["consent"]
    return unless user.analytics_consent.nil? && User::ANALYTICS_CONSENTS.include?(choice)

    user.record_analytics_consent!(choice)
  end

  def report_confirmed_signup(owner, company, answers)
    analytics = answers[:analytics].to_h.stringify_keys
    adopt_analytics_choice(owner, analytics)
    Analytics.alias_anonymous(user: owner, anonymous_id: analytics["anonymous_id"])
    minutes = ((Time.current - answers[:issued_at]) / 60).round if answers[:issued_at]
    Analytics.capture("workspace_created", user: owner, company: company,
                                           props: { auth_method: "magic_link", minutes_since_email: minutes })
  end

  # The anonymous id rides along only when the page was allowed to report.
  def analytics_answers
    given = params.fetch(:workspace, {}).permit(:analytics_consent, :analytics_id)
    consent = given[:analytics_consent].presence_in(User::ANALYTICS_CONSENTS)
    { "consent" => consent, "anonymous_id" => (given[:analytics_id].presence if consent == "granted") }.compact
  end

  # sign_in resets the session, so this runs after it rather than before.
  def forget_marketplace_license
    session.delete(:marketplace_license_id)
  end

  def send_confirmation(form)
    WorkspaceSignupMailer.confirm(
      email: form.email, workspace_name: form.name, token: ticket_for(form)
    ).deliver_later
    if analytics_answers["consent"] == "granted"
      Analytics.capture_anonymous("signup_email_sent", distinct_id: analytics_answers["anonymous_id"])
    end
    redirect_to new_workspace_path(sent: form.email)
  end

  def ticket_for(form)
    WorkspaceSignupTicket.issue(name: form.name, email: form.email, marketplace_license_id: marketplace_license&.id,
                                acceptance: acceptance_given(form), analytics: analytics_answers)
  end

  def acceptance_given(form)
    LegalAcceptance::Evidence.from(request) if form.accept_terms
  end

  # The emailed link first, the session second: the ticket says which
  # subscription this arrival is about, the session holds whatever was left
  # there last, and they differ when a confirmation link for one subscription
  # is opened in a browser still holding another.
  def marketplace_license
    return @marketplace_license if defined?(@marketplace_license)

    id = ticket_answers&.dig(:marketplace_license_id) || session[:marketplace_license_id]
    @marketplace_license = id && MarketplaceLicense.find_by(id: id)
  end

  def ticket_answers
    return nil if params[:token].blank?

    @ticket_answers = WorkspaceSignupTicket.decode(params[:token]) unless defined?(@ticket_answers)
    @ticket_answers
  end

  def refuse(**errors)
    redirect_to new_workspace_path, inertia: { errors: errors }
  end

  # The address goes back into the URL rather than only into the form, so the
  # next render can work out whether the domain is already taken. Without it a
  # buyer who is not signed in gets "already has a workspace — ask someone there
  # to invite you" on a field, which is advice for a stranger and wrong for
  # somebody who has just paid.
  #
  # Separate from `refuse` rather than a keyword on it: `email` is itself one of
  # the error keys this form produces, and a keyword would swallow it.
  def refuse_signup(form)
    redirect_to new_workspace_path(email: form.email), inertia: { errors: form.errors.to_hash(true) }
  end

  def props
    form = WorkspaceOnboardingForm.new(user: current_user)
    {
      suggested_domain: form.email_domain,
      suggested_name: form.email_domain.to_s.split(".").first&.capitalize,
      # Present once a link has gone out, which is the whole of that screen: the
      # address it went to, so the person knows which inbox to open.
      sent_to: params[:sent].presence,
      # Carried from the sign-in screen, where the address was typed first.
      suggested_email: safe_email_param,
      # A stranger types the address they will own the workspace with; someone
      # signed in has already proved theirs and is not asked again.
      needs_email: !signed_in?,
      # Where the domain already has a workspace, which is the whole of that
      # screen: the form could only be refused, so what the person needs is the
      # way into the workspace that exists.
      claimed_domain: claimed_domain&.to_h,
      # Someone already working in a workspace has one to go back to, rather than
      # only a way to sign out.
      has_workspace: signed_in? && current_user.company_memberships.active.exists?,
      # A buyer reaching that screen has paid for a subscription that now has no
      # workspace to attach to, and the screen has to say so.
      marketplace_subscription: marketplace_license.present?,
      # How far their request to have it applied has got, if they made one.
      subscription_request: subscription_request,
      # What they get before anyone asks them for a card, which is the part of
      # the bargain the form was silent about. Nil for a Marketplace buyer: AWS
      # bills them from the first minute, so there is no trial to promise.
      trial_days: (Billing::Trial.days if marketplace_license.nil?),
      # Links for the box the creator ticks; nil where nothing has to be accepted.
      terms: (legal_terms_props if LegalDocument.acceptance_required?)
    }
  end

  def legal_terms_props
    {
      terms_of_service_url: legal_terms_of_service_path,
      terms_of_use_url: legal_terms_of_use_path,
      privacy_policy_url: legal_privacy_policy_path
    }
  end

  # `check-email` is the only one that comes from the URL, because it is the one
  # moment nothing has been written yet: a link has gone out and until it is
  # opened there is no request to read. The rest is read off the licence, so a
  # reload an hour later says the same thing as the redirect did.
  def subscription_request
    return "check-email" if params[:asked] == "check-email"
    return nil if marketplace_license.nil?

    marketplace_license.proposal_state
  end

  # Read off a proved address for somebody signed in, and off the typed one for
  # a Marketplace buyer, who is signed out on purpose and has nothing else. Not
  # for anyone else: see Auth::ClaimedDomain.for_email.
  def claimed_domain
    return Auth::ClaimedDomain.for_member(current_user) if signed_in? && current_user.company_memberships.exists?
    return Auth::ClaimedDomain.for(current_user) if signed_in?
    return nil if marketplace_license.nil?

    Auth::ClaimedDomain.for_email(safe_email_param)
  end

  # Echoed back into the form only when it actually looks like an address, so the
  # page cannot be made to display arbitrary text through a link.
  def safe_email_param
    email = params[:email].to_s.strip.downcase
    email.match?(URI::MailTo::EMAIL_REGEXP) ? email : nil
  end

  def workspace_params
    params.fetch(:workspace, {}).permit(:name, :email, :email_domain, :accept_terms)
  end

  # A Marketplace buyer is not a stranger signing up: a LIVE subscription is
  # the authorisation REGISTRATION_ENABLED withholds from everyone else. An
  # ended one authorises nothing, and a workspace made on it would be blocked
  # from birth.
  def require_self_serve_signup
    return if Deployment.self_serve_signup?
    return if marketplace_license&.live?

    redirect_to login_path(error: "no_workspace")
  end

  # A super admin belongs nowhere on purpose, and an operator impersonating
  # someone must not accept the Terms in their name. Anyone else may start a
  # workspace for their own domain, whatever others they are already in: the
  # domain, one workspace each, is the limit, and the form holds it.
  def refuse_operator
    redirect_to root_path if signed_in? && (current_user.super_admin? || impersonated?)
  end
end
