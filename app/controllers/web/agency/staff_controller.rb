# frozen_string_literal: true

# The agency's people (docs/design/agency-partners.md §4.2): their role in the
# agency, which clients they work in and the role they hold there.
class Web::Agency::StaffController < Web::Agency::ApplicationController
  before_action :require_agency_admin, except: :index

  def index
    staff = @agency.staff.includes(:user, :client_assignments).to_a
                   .sort_by { |member| member.user.name.to_s.downcase }
    render inertia: "Agency/Staff/Index", props: {
      staff: staff.map { |member| staff_row(member) },
      clients: client_companies.map { |company| { id: company.id, name: company.name } }
    }
  end

  def create
    result = Agencies::StaffInvitation.call(agency: @agency, inviter: current_user, email: params[:email],
                                            role: params[:role], client_role: params[:client_role],
                                            all_clients: params[:all_clients], company_ids: params[:company_ids])
    if result.ok?
      redirect_to agency_staff_index_path(agency_slug: @agency.slug), notice: result.message
    else
      redirect_to agency_staff_index_path(agency_slug: @agency.slug), inertia: { errors: result.errors }
    end
  end

  def update
    member = @agency.staff.find(params[:id])
    member.assign_attributes(update_params)
    conflicts = direct_member_conflicts(member)
    if conflicts.any?
      return redirect_to agency_staff_index_path(agency_slug: @agency.slug),
                         inertia: { errors: { company_ids: "#{member.user.name} is already a member of " \
                                                           "#{conflicts.to_sentence} and keeps that membership" } }
    end

    AgencyMembership.transaction do
      member.save!
      member.assign_clients!(params[:company_ids]) if params.key?(:company_ids)
    end
    redirect_to agency_staff_index_path(agency_slug: @agency.slug), notice: "Saved #{member.user.name}"
  rescue ActiveRecord::RecordInvalid => e
    redirect_to agency_staff_index_path(agency_slug: @agency.slug), inertia: { errors: e.record.errors.to_hash(true) }
  end

  def destroy
    member = @agency.staff.find(params[:id])
    if member.user_id == current_user.id
      return redirect_to agency_staff_index_path(agency_slug: @agency.slug), alert: "Ask another admin to remove you"
    end

    if member.revoke!
      redirect_to agency_staff_index_path(agency_slug: @agency.slug), notice: "#{member.user.name} left the agency"
    end
  rescue ActiveRecord::RecordInvalid => e
    redirect_to agency_staff_index_path(agency_slug: @agency.slug), alert: e.record.errors.full_messages.to_sentence
  end

  def resend
    member = @agency.staff.with_state(:invited).find(params[:id])
    member.update!(invited_at: Time.current)
    AgencyMailer.staff_invitation(member).deliver_later
    redirect_to agency_staff_index_path(agency_slug: @agency.slug), notice: "Invitation sent to #{member.user.email} again"
  end

  private

  def update_params
    %i[role client_role all_clients].filter_map { |key| [ key, params[key] ] if params.key?(key) }.to_h
  end

  # A person who is already a direct member of a client keeps that row; giving
  # them that client is refused with the reason rather than silently skipped.
  def direct_member_conflicts(member)
    ids = Array(params[:company_ids]).map(&:to_i)
    return [] if ids.empty?

    Company.where(id: CompanyMembership.direct.not_revoked.where(user_id: member.user_id, company_id: ids)
                                       .select(:company_id)).order(:name).pluck(:name)
  end

  def staff_row(member)
    { id: member.id, user_id: member.user_id, name: member.user.name, email: member.user.email,
      role: member.role.to_s, client_role: member.client_role.to_s, all_clients: member.all_clients,
      state: member.state.to_s, invitation_expired: member.invitation_expired?,
      company_ids: member.client_assignments.map(&:company_id), is_self: member.user_id == current_user.id }
  end
end
