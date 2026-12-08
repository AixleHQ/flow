# frozen_string_literal: true

module Admin
  # Partner agencies (docs/design/agency-partners.md §8.3): created after the
  # contract is signed, suspended or terminated here; their staff, clients, own
  # workspaces and delegated rows are managed from the agency's page.
  class AgenciesController < Admin::ApplicationController
    before_action :require_agencies

    def create
      agency = Agency.new(resource_params.merge(created_by: true_user))
      if agency.save
        redirect_to admin_agency_path(agency), notice: "#{agency.name} created"
      else
        render :new, locals: { page: Administrate::Page::Form.new(dashboard, agency) }, status: :unprocessable_content
      end
    end

    def suspend
      requested_resource.suspend!
      redirect_to admin_agency_path(requested_resource), notice: "Suspended: its people are out of every client"
    end

    def reactivate
      requested_resource.reactivate!
      redirect_to admin_agency_path(requested_resource), notice: "Reactivated: its people are back in their clients"
    end

    def terminate
      requested_resource.terminate!(by: true_user)
      redirect_to admin_agency_path(requested_resource), notice: "Terminated: every attachment has ended"
    end

    def add_staff
      result = Agencies::StaffInvitation.call(agency: requested_resource, inviter: true_user, email: params[:email],
                                              role: params[:role], client_role: params[:client_role],
                                              all_clients: params[:all_clients])
      flash_result(result.ok? ? { notice: result.message } : { alert: result.errors.values.flatten.to_sentence })
    end

    # Attaches a workspace, or moves it here from another agency (§5.4).
    def attach
      company = Company.find(params.require(:company_id))
      if AgencyAttachment.live.exists?(company_id: company.id)
        AgencyAttachment.move!(company, to: requested_resource, by: true_user)
      else
        AgencyAttachment.start!(agency: requested_resource, company: company, source: "operator", approved_by: true_user)
      end
      flash_result(notice: "#{company.name} is now a client of #{requested_resource.name}")
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => e
      flash_result(alert: e.message)
    end

    def end_attachment
      attachment = requested_resource.attachments.live.find(params.require(:attachment_id))
      attachment.end!(reason: "ended_by_operator", by: true_user)
      flash_result(notice: "#{attachment.company.name} is no longer a client")
    end

    def add_own_workspace
      company = Company.find(params.require(:company_id))
      requested_resource.own_workspaces.create!(company: company)
      flash_result(notice: "#{company.name} recorded as the agency's own workspace")
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => e
      flash_result(alert: e.message)
    end

    def remove_own_workspace
      requested_resource.own_workspaces.find(params.require(:own_workspace_id)).destroy!
      flash_result(notice: "Removed")
    end

    # An operator takes one person out of one client (§6.3). The agency's records
    # change too, so the next sync does not put them back.
    def revoke_row
      row = requested_resource.company_memberships.find(params.require(:company_membership_id))
      Agencies::Revocation.call(row)
      flash_result(notice: "#{row.user.name} is out of #{row.company.name}")
    end

    private

    def require_agencies
      raise ActionController::RoutingError, "Not Found" unless Agencies.enabled?
    end

    def flash_result(flash)
      redirect_to admin_agency_path(requested_resource), **flash
    end

    def find_resource(param) = Agency.find_by!(slug: param)

    def default_sorting_attribute = :name
  end
end
