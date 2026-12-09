# frozen_string_literal: true

# What the person is notified about: a switch per kind and the projects they muted
# (docs/design/notifications.md, "Settings").
class Web::Profile::NotificationsController < Web::ApplicationController
  layout "inertia"

  before_action :require_auth

  def show
    render inertia: "Profile/Notifications", props: { settings: Notifications::Preferences.payload(current_user) }
  end

  def update
    current_user.update!(inbox_digest: params[:digest]) if params.key?(:digest)
    if params.key?(:kinds)
      Notifications::Preferences.update(current_user, params.require(:kinds).permit(*Notifications::Registry.keys).to_h)
    end
    redirect_back fallback_location: profile_notifications_path
  rescue Notifications::Registry::UnknownKind => e
    redirect_back fallback_location: profile_notifications_path, alert: e.message
  end

  def reset
    Notifications::Preferences.reset(current_user)
    redirect_to profile_notifications_path, notice: "Notification settings reset to the defaults"
  end

  private

  def require_auth
    redirect_to login_path unless signed_in?
  end
end
