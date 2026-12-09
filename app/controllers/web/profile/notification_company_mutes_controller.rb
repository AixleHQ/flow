# frozen_string_literal: true

# Turning the Inbox off, and on again, for one whole workspace
# (docs/design/agency-partners.md §6.5): someone in fifty workspaces mutes the
# ones they only look in now and then.
class Web::Profile::NotificationCompanyMutesController < Web::ApplicationController
  before_action -> { redirect_to login_path unless signed_in? }

  def create
    company = current_user.company_memberships.active.find_by!(company_id: params[:company_id]).company
    NotificationCompanyMute.find_or_create_by!(user: current_user, company: company)
    redirect_back fallback_location: profile_notifications_path, notice: "Inbox muted for #{company.name}"
  end

  def destroy
    NotificationCompanyMute.where(user: current_user, company_id: params[:company_id]).destroy_all
    redirect_back fallback_location: profile_notifications_path, notice: "Inbox on again"
  end
end
