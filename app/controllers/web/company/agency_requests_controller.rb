# frozen_string_literal: true

# A client admin answers an agency's request to work in the workspace
# (docs/design/agency-partners.md §5.2). A workspace already paying us then waits
# for an operator (§5.3).
class Web::Company::AgencyRequestsController < Web::Company::ApplicationController
  include NotFoundPage

  before_action -> { render_not_found unless Agencies.enabled? }

  def accept
    request_record = pending_request
    attachment = request_record.accept!(by: current_user)
    notice = if attachment
               "#{request_record.agency.name} now works with #{current_company.name}"
    else
               "Accepted. #{request_record.agency.name} starts once we have confirmed it."
    end
    redirect_to company_settings_partner_path, notice: notice
  rescue ActiveRecord::RecordInvalid => e
    redirect_to company_settings_partner_path, alert: e.record.errors.full_messages.to_sentence
  end

  def decline
    pending_request.decline!(by: current_user)
    redirect_to company_settings_partner_path, notice: "Declined"
  rescue ActiveRecord::RecordInvalid => e
    redirect_to company_settings_partner_path, alert: e.record.errors.full_messages.to_sentence
  end

  private

  def pending_request
    AgencyClientRequest.with_kind(:request).find_by!(id: params[:id], company_id: current_company.id)
  end
end
