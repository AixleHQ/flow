# frozen_string_literal: true

# The link in AgencyMailer.proposal (docs/design/agency-partners.md §5.1): the
# client's admin reads what the agency proposed, accepts the Terms for their
# company and creates the workspace, which starts attached to the agency.
# Nothing exists before this: the workspace claims the address's domain, which
# only someone with an address at it may do.
class Web::AgencyProposalsController < Web::ApplicationController
  include NotFoundPage

  layout "inertia"

  skip_analytics_capture

  skip_before_action :enforce_workspace
  skip_before_action :enforce_onboarding
  skip_before_action :enforce_company_auth_policy
  skip_before_action :enforce_legal_acceptance
  skip_before_action :redirect_super_admin_to_admin_panel

  before_action :require_agencies

  def show
    render inertia: "Agency/Proposal", props: {
      state: page_state, agency_name: proposal&.agency&.name, workspace_name: proposal&.workspace_name,
      email: proposal&.email, terms: LegalDocument.acceptance_required?
    }
  end

  def create
    return redirect_to agency_proposal_path(token: params[:token]) unless page_state == "create"

    form = WorkspaceOnboardingForm.new(name: proposal.workspace_name, email: proposal.email,
                                       accept_terms: params[:accept_terms])
    existing = User.find_by(email: form.email)
    return refuse(base: "That account cannot create a workspace.") if existing && !existing.authenticatable?

    owner = form.owner_for(existing)
    acceptance = LegalAcceptance::Evidence.from(request) if form.accept_terms
    return refuse(**form.errors.to_hash(true)) unless form.save(owner, acceptance: acceptance)

    proposal.fulfil_proposal!(form.company, owner: owner)
    sign_in(owner, provider: IdentityProvider.deployment!("magic_link")) unless signed_in? && current_user.id == owner.id
    session[:current_company_id] = form.company.id
    redirect_to onboarding_path, notice: "#{form.company.name} is ready"
  end

  private

  def require_agencies
    render_not_found unless Agencies.enabled?
  end

  def proposal
    return @proposal if defined?(@proposal)

    @proposal = AgencyClientRequest.find_by_token_for(:proposal, params[:token])
    @proposal = nil if @proposal && (!@proposal.proposal? || !@proposal.pending? || @proposal.expired_now? ||
                                     !@proposal.agency.active?)
    @proposal
  end

  def page_state
    return "expired" unless proposal
    return "wrong_account" if signed_in? && !current_user.email.casecmp?(proposal.email)

    "create"
  end

  def refuse(**errors)
    redirect_to agency_proposal_path(token: params[:token]), inertia: { errors: errors }
  end
end
