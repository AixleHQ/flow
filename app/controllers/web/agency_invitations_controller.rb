# frozen_string_literal: true

# The link in AgencyMailer.staff_invitation. Opening it is proof of the address,
# as a magic link is, so accepting signs the invitee in when nobody is.
class Web::AgencyInvitationsController < Web::ApplicationController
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
    render inertia: "Agency/Invitation", props: {
      state: page_state, agency_name: membership&.agency&.name, invited_email: membership&.user&.email,
      current_email: current_user&.email
    }
  end

  def create
    return redirect_to agency_invitation_path(token: params[:token]) unless page_state == "accept"

    member = membership
    member.with_lock { member.accept! if member.invited? }
    sign_in(member.user, provider: IdentityProvider.deployment!("magic_link")) unless signed_in?
    redirect_to agency_console_path(agency_slug: member.agency.slug), notice: "Welcome to #{member.agency.name}"
  end

  private

  def require_agencies
    render_not_found unless Agencies.enabled?
  end

  def membership
    return @membership if defined?(@membership)

    @membership = AgencyMembership.find_by_token_for(:invitation, params[:token])
    @membership = nil if @membership && (!@membership.agency.active? || @membership.invitation_expired?)
    @membership
  end

  def page_state
    return "expired" unless membership
    return "wrong_account" if signed_in? && current_user.id != membership.user_id

    "accept"
  end
end
