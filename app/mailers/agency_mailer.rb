# frozen_string_literal: true

# Mail about agencies (docs/design/agency-partners.md §8.4): to the agency's staff
# about their agency, and to a client's people about the agency asking for them.
class AgencyMailer < ApplicationMailer
  helper_method :strong

  def staff_invitation(agency_membership)
    @agency = agency_membership.agency
    @inviter = agency_membership.invited_by
    @url = agency_invitation_url(token: agency_membership.generate_token_for(:invitation))

    mail(to: agency_membership.user.email, subject: "Join #{@agency.name} on Aixle Flow")
  end

  def clients_given(agency_id, user_id, company_ids)
    @agency = Agency.find_by(id: agency_id)
    user = User.find_by(id: user_id)
    @companies = Company.where(id: company_ids).order(:name).to_a
    return if @agency.nil? || user.nil? || @companies.empty?

    @url = agency_console_url(agency_slug: @agency.slug)
    mail(to: user.email, subject: "#{@agency.name}: you now work in #{@companies.map(&:name).to_sentence}")
  end

  # The signed link that creates the workspace (§5.1). Only the address it was
  # sent to can open it.
  def proposal(request)
    @request = request
    @agency = request.agency
    @url = agency_proposal_url(token: request.generate_token_for(:proposal))
    @days = (AgencyClientRequest::VALID_FOR / 1.day).to_i

    mail(to: request.email, subject: "#{@agency.name} set up an Aixle Flow workspace for you")
  end

  def request_received(request, admin)
    @request = request
    @agency = request.agency
    @company = request.company
    @url = company_settings_partner_url(company_slug: @company.slug)
    @days = (AgencyClientRequest::VALID_FOR / 1.day).to_i

    mail(to: admin.email, subject: "#{@agency.name} asks to work in #{@company.name}")
  end

  def request_answered(request)
    @request = request
    @agency = request.agency
    recipient = request.requested_by
    return if recipient.nil?

    @url = agency_clients_url(agency_slug: @agency.slug)
    @what = request.proposal? ? "Your proposal of #{request.workspace_name}" : "Your request to #{request.company&.name}"
    @outcome = request.completed? ? "accepted" : request.state.to_s.humanize(capitalize: false)
    mail(to: recipient.email, subject: "#{@what} was #{@outcome}")
  end

  private

  def strong(value)
    ActionController::Base.helpers.content_tag(:strong, value, style: "color:#d1cfcd; font-weight:600;")
  end
end
