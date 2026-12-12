# frozen_string_literal: true

# The person's Inbox (docs/design/notifications.md): every notification for them, across
# their companies. Not under /company/<slug>, because nothing here is a company's.
class Web::NotificationsController < Web::ApplicationController
  layout "inertia"

  PAGE = 50
  MAX_LIMIT = 500

  before_action :require_auth

  def index
    tab = Notifications::Inbox::TABS.include?(params[:tab]) ? params[:tab] : "all"
    scope = Notifications::Inbox.filtered(current_user, tab: tab, company_id: params[:company_id].presence,
                                                        project_id: params[:project_id].presence)
    items = scope.includes(:company).limit(limit + 1).to_a
    page = Notifications::Inbox.preload_quotes(items.first(limit))

    render inertia: "Notifications/Index", props: {
      notifications: page.map { |notification| NotificationResource.new(notification).to_h },
      has_more: items.size > limit,
      limit: limit,
      filters: { tab: tab, company_id: params[:company_id].presence&.to_i, project_id: params[:project_id].presence&.to_i },
      counts: -> { { needs_action: Notifications::Inbox.needs_action_count(current_user) } },
      options: -> { Notifications::Inbox.filter_options(current_user) }
    }
  end

  # Opening an item reads it and goes where it points. An Inertia visit that follows a redirect
  # drops the target's #fragment, so a target with one is opened as a full page visit.
  def show
    notification = find_notification
    notification.update!(read_at: Time.current) if notification.unread?
    Notifications.broadcast([ current_user.id ])
    target = notification.kind_definition.target_path(notification) || notifications_path
    redirect_to target, inertia: { full_page: target.include?("#") }
  end

  def update
    notification = find_notification
    case params[:state]
    when "read" then notification.update!(read_at: notification.read_at || Time.current)
    when "unread" then notification.update!(read_at: nil)
    when "archived" then notification.update!(archived_at: Time.current, read_at: notification.read_at || Time.current)
    else return redirect_back_or_to(notifications_path, alert: "Unknown change")
    end
    Notifications.broadcast([ current_user.id ])
    redirect_back_or_to notifications_path
  rescue ActiveRecord::RecordNotUnique
    # Repeats collapse into the one unread item of their group, and a newer one is unread already.
    redirect_back_or_to notifications_path, alert: "A newer notification about this is already unread"
  end

  def mark_all_read
    Notifications::Inbox.mark_all_read(current_user, company_id: params[:company_id].presence,
                                                     project_id: params[:project_id].presence)
    redirect_back_or_to notifications_path
  end

  private

  def require_auth
    redirect_to login_path unless signed_in?
  end

  def find_notification
    Notifications::Inbox.visible(current_user).find(params[:id])
  end

  def limit
    @limit ||= (params[:limit].presence || PAGE).to_i.clamp(PAGE, MAX_LIMIT)
  end
end
