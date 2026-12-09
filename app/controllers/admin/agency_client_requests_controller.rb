# frozen_string_literal: true

module Admin
  # The approval queue (docs/design/agency-partners.md §5.3): a workspace already
  # paying us is attached to an agency only once an operator approves.
  class AgencyClientRequestsController < Admin::ApplicationController
    before_action -> { raise ActionController::RoutingError, "Not Found" unless Agencies.enabled? }

    def approve
      requested_resource.approve!(by: true_user)
      redirect_to admin_agency_client_request_path(requested_resource), notice: "Approved: the attachment has started"
    rescue ActiveRecord::RecordInvalid => e
      redirect_to admin_agency_client_request_path(requested_resource), alert: e.record.errors.full_messages.to_sentence
    end

    def reject
      requested_resource.reject!(by: true_user)
      redirect_to admin_agency_client_request_path(requested_resource), notice: "Rejected"
    rescue ActiveRecord::RecordInvalid => e
      redirect_to admin_agency_client_request_path(requested_resource), alert: e.record.errors.full_messages.to_sentence
    end

    def default_sorting_attribute = :id
    def default_sorting_direction = :desc
  end
end
