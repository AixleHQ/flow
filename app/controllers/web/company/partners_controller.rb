# frozen_string_literal: true

# Settings → Partner (docs/design/agency-partners.md §8.2): the agency that works
# in this workspace, since when, its people here, what still runs as them, and
# a request from an agency waiting for an answer. The client sees the agency's
# access but does not control it (§6.3).
class Web::Company::PartnersController < Web::Company::ApplicationController
  include NotFoundPage

  before_action -> { render_not_found unless Agencies.enabled? }

  def show
    attachment = AgencyAttachment.live.includes(:agency).find_by(company_id: current_company.id)
    render inertia: "Company/Settings/PartnerPage", props: {
      partner: attachment && partner_props(attachment),
      past: AgencyAttachment.where(company_id: current_company.id).where.not(ends_at: nil).includes(:agency)
                            .order(ends_at: :desc).map { |past| span(past) },
      requests: AgencyClientRequest.with_kind(:request).with_state(:pending).where(company_id: current_company.id)
                                   .where(expires_at: Time.current..).includes(:agency, :requested_by)
                                   .order(:created_at).map { |request| request_props(request) },
      awaiting_approval: AgencyClientRequest.with_state(:awaiting_approval).where(company_id: current_company.id)
                                            .includes(:agency).map { |request| request_props(request) },
      can_answer: current_membership.admin? && !current_membership.delegated?
    }
  end

  private

  def partner_props(attachment)
    agency = attachment.agency
    span(attachment).merge(
      contact_email: agency.contact_email,
      people: Agencies::ClientPeople.for(current_company, agency),
      handover: Agencies::Handover.new(current_company, agency_ids: [ agency.id ]).to_h
    )
  end

  def span(attachment)
    { agency_name: attachment.agency.name, since: attachment.starts_at.utc.iso8601,
      until: attachment.ends_at&.utc&.iso8601 }
  end

  def request_props(request)
    { id: request.id, agency_name: request.agency.name, requested_by: request.requested_by&.name,
      created_at: request.created_at.utc.iso8601, expires_at: request.expires_at.utc.iso8601,
      needs_approval: Agencies::Approval.needed?(current_company) }
  end
end
