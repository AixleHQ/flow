# frozen_string_literal: true

# The agency's clients (docs/design/agency-partners.md §8.1): who they are, since
# when, the proposals and requests still open, and for one client who of the
# agency works there and what would stop the day they leave.
class Web::Agency::ClientsController < Web::Agency::ApplicationController
  before_action :require_agency_admin, only: :release

  def index
    attachments = @agency.attachments.live.includes(:company).order("companies.name").references(:company)
    people = CompanyMembership.active.where(agency_id: @agency.id).group(:company_id).count
    mine = current_user.company_memberships.active.where(agency_id: @agency.id).pluck(:company_id).to_set

    render inertia: "Agency/Clients/Index", props: {
      clients: attachments.map { |attachment| client_row(attachment, people, mine) },
      requests: open_requests
    }
  end

  def show
    attachment = @agency.attachments.live.find_by!(company_id: params[:id])
    company = attachment.company
    member = current_user.company_memberships.active.find_by(company_id: company.id)
    people = Agencies::ClientPeople.for(company, @agency)

    render inertia: "Agency/Clients/Show", props: {
      client: client_row(attachment, { company.id => people.size }, member ? Set[company.id] : Set.new),
      people: people,
      handover: Agencies::Handover.new(company, agency_ids: [ @agency.id ]).to_h
    }
  end

  def release
    attachment = @agency.attachments.live.find_by!(company_id: params[:id])
    attachment.end!(reason: "released_by_agency", by: current_user)
    redirect_to agency_clients_path(agency_slug: @agency.slug), notice: "#{attachment.company.name} is no longer a client"
  end

  private

  def client_row(attachment, people, mine)
    company = attachment.company
    status = Billing::AccountClassification.new(company).account_status(with_segment: false)
    { id: company.id, name: company.name, slug: company.slug, since: attachment.starts_at.utc.iso8601,
      source: attachment.source.to_s, account_status: status, people_count: people[company.id] || 0,
      can_open: mine.include?(company.id) }
  end

  # A request nobody has answered yet is one row per address with no workspace
  # named: which workspaces it reached, if any, is the client's to tell
  # (Agencies::ClientRequests.ask).
  def open_requests
    requests = @agency.client_requests.open.includes(:requested_by).order(created_at: :desc).to_a
    unanswered, answered = requests.partition { |request| request.request? && request.pending? }
    names = Company.where(id: answered.filter_map(&:company_id)).pluck(:id, :name).to_h
    (answered + unanswered.uniq(&:email)).sort_by(&:created_at).reverse.map do |request|
      request_row(request, names[request.company_id])
    end
  end

  def request_row(request, company_name)
    { id: request.id, kind: request.kind.to_s, state: request.state.to_s, email: request.email,
      workspace_name: request.workspace_name, company_name: company_name,
      requested_by: request.requested_by&.name, created_at: request.created_at.utc.iso8601,
      expires_at: request.expires_at.utc.iso8601 }
  end
end
