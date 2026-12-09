# frozen_string_literal: true

# An agency admin proposes a new workspace to a client, or asks an existing one to
# accept the agency (docs/design/agency-partners.md §5.1, §5.2).
class Web::Agency::ClientRequestsController < Web::Agency::ApplicationController
  before_action :require_agency_admin

  def create
    result = if params[:kind] == "proposal"
               Agencies::ClientRequests.propose(agency: @agency, by: current_user, email: params[:email],
                                                workspace_name: params[:workspace_name])
    else
               Agencies::ClientRequests.ask(agency: @agency, by: current_user, email: params[:email])
    end

    if result.ok?
      redirect_to agency_clients_path(agency_slug: @agency.slug), notice: result.message
    else
      redirect_to agency_clients_path(agency_slug: @agency.slug), inertia: { errors: result.errors }
    end
  end

  def resend
    request = @agency.client_requests.with_kind(:proposal).with_state(:pending).find(params[:id])
    AgencyMailer.proposal(request).deliver_later
    redirect_to agency_clients_path(agency_slug: @agency.slug), notice: "Sent the link to #{request.email} again"
  end

  # Withdrawing an unanswered request withdraws it from every workspace the
  # address reached: the console showed them as one.
  def destroy
    request = @agency.client_requests.open.find(params[:id])
    withdrawn = if request.request? && request.pending?
                  @agency.client_requests.with_kind(:request).with_state(:pending).where(email: request.email)
    else
                  [ request ]
    end
    withdrawn.each(&:withdraw!)
    redirect_to agency_clients_path(agency_slug: @agency.slug), notice: "Withdrawn"
  end
end
