# frozen_string_literal: true

# The person's agency credentials (docs/design/agency-partners.md §6.6): one per
# runtime, shared by every client they work in. They are connected from the
# profile inside any of those clients, which stores them here.
class Web::Agency::AgentsController < Web::Agency::ApplicationController
  def show
    render inertia: "Agency/Agents/Show", props: {
      credentials: @staff.credentials.map { |credential| AgentCredentialResource.new(credential).to_h },
      runtime_order: @staff.runtime_order,
      connect_client_name: first_client&.name
    }
  end

  # Connecting runs a login inside a workspace, so it happens on the profile in one
  # of the person's clients; whatever is connected there is stored on the agency.
  def connect
    client = first_client
    unless client
      return redirect_to agency_agents_path(agency_slug: @agency.slug),
                         alert: "You need at least one client to connect an agent from."
    end

    session[:current_company_id] = client.id
    redirect_to profile_path
  end

  def update
    order = Array(params[:runtime_order]).map(&:to_s)
    @staff.update!(runtime_order: order | @staff.runtime_order)
    redirect_to agency_agents_path(agency_slug: @agency.slug), notice: "Runtime order saved"
  rescue ActiveRecord::RecordInvalid => e
    redirect_to agency_agents_path(agency_slug: @agency.slug), inertia: { errors: e.record.errors.to_hash(true) }
  end

  def destroy
    credential = @staff.credentials_scope.find(params[:id])
    credential.destroy!
    redirect_to agency_agents_path(agency_slug: @agency.slug),
                notice: "#{credential.agent_type.titleize} disconnected from every client"
  end

  private

  def first_client
    @first_client ||= current_user.company_memberships.active.where(agency_id: @agency.id).includes(:company)
                                  .min_by { |row| row.company.name.downcase }&.company
  end
end
