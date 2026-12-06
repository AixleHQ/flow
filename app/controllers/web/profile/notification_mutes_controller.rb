# frozen_string_literal: true

# Projects the person muted: nothing from them reaches the Inbox but the kinds that pass a
# mute, a step waiting for their decision among them.
class Web::Profile::NotificationMutesController < Web::ApplicationController
  layout "inertia"

  before_action :require_auth

  def create
    project = Project.for_user(current_user).find(params.require(:project_id))
    Notifications::Preferences.mute(current_user, project)
    redirect_back fallback_location: profile_notifications_path, notice: "#{project.name} muted"
  end

  def destroy
    Notifications::Preferences.unmute(current_user, params[:project_id])
    redirect_back fallback_location: profile_notifications_path
  end

  private

  def require_auth
    redirect_to login_path unless signed_in?
  end
end
