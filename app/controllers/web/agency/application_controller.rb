# frozen_string_literal: true

# The agency console, /agency/<slug>/… (docs/design/agency-partners.md §8.1): the
# agency's dashboard, clients, staff and the person's agency credentials. Never
# a client's workflows, sessions, files or secrets — those are reached inside
# the client, through the person's delegated membership.
class Web::Agency::ApplicationController < Web::ApplicationController
  include NotFoundPage

  layout "inertia"

  # Neither is about this page: the console belongs to no workspace.
  skip_before_action :enforce_workspace
  skip_before_action :enforce_onboarding

  before_action :require_auth
  before_action :require_agencies
  before_action :require_staff

  inertia_share do
    next {} unless @agency

    { agency: { id: @agency.id, slug: @agency.slug, name: @agency.name, state: @agency.state.to_s,
                role: @staff.role.to_s, can_manage: agency_admin? && @agency.active? } }
  end

  private

  def require_auth
    redirect_to login_path unless signed_in?
  end

  def require_agencies
    render_not_found unless Agencies.enabled?
  end

  def require_staff
    @agency = ::Agency.where.not(state: "terminated").find_by(slug: params[:agency_slug])
    @staff = @agency&.active_membership_for(current_user)
    render_not_found unless @staff
  end

  def agency_admin? = @staff&.admin? || false

  def require_agency_admin
    return if agency_admin? && @agency.active?

    redirect_back fallback_location: agency_console_path(agency_slug: @agency.slug),
                  alert: "Only an admin of an active agency can do that."
  end

  def client_companies
    @agency.clients.order(:name)
  end
end
