# frozen_string_literal: true

module PersonalTools
  class ListMyNotifications < Base
    tool do
      display_name "List My Notifications"
      description "List the notifications in your Inbox, newest first: steps waiting for your decision, runs " \
                  "that failed or finished, tasks assigned to you, comments on your tasks and changes to your " \
                  "teams and roles. Each item says what happened, whether you have read it, whether it still " \
                  "needs your action, and the page it points to. Reading the list does not mark anything read."
      audience :user
      tags :account
      read_only
      returns total: :integer, has_more: :boolean,
              notifications: [ { id: :integer, kind: :string, category: enum(*Notifications::Kind::CATEGORIES.keys),
                                 text: :string, details: optional([ :string ]), quote: optional(:string),
                                 project_id: optional(:integer), company: :string, unread: :boolean,
                                 needs_action: :boolean, count: :integer, at: :string, url: optional(:string) } ]
      param :unread_only, type: :boolean, description: "Only the notifications you have not read (default false)."
      param :needs_action, type: :boolean,
            description: "Only the ones still waiting for you: a step's decision, a login to renew, a join " \
                         "request to answer (default false)."
      param :project_id, type: :integer, description: "Only this project's notifications."
      param :limit, type: :integer, description: "Notifications per page (default 20, cap 100)."
      param :offset, type: :integer,
            description: "Notifications to skip before the page starts (default 0). The response carries " \
                         "`total` and `has_more`."
    end

    DEFAULT_LIMIT = 20
    MAX_LIMIT = 100

    def execute
      scope = notifications
      total = scope.count
      offset = [ params[:offset].to_i, 0 ].max
      page = Notifications::Inbox.preload_quotes(scope.includes(:company).limit(requested_limit).offset(offset).to_a)

      success(total: total, has_more: offset + page.size < total,
              notifications: page.map { |notification| row(notification) })
    end

    private

    def notifications
      tab = if truthy?(params[:needs_action]) then "needs_action"
      elsif truthy?(params[:unread_only]) then "unread"
      else "all"
      end
      scope = Notifications::Inbox.filtered(user, tab: tab).where(company_id: membership_company_ids)
      scope = scope.where(project_id: accessible_projects.select(:id)) if pinned_project
      scope = scope.where(project_id: find_project!.id) if params[:project_id].present?
      scope
    end

    def row(notification)
      kind = notification.kind_definition
      path = kind.target_path(notification)
      {
        id: notification.id, kind: notification.kind, category: kind.category.to_s,
        text: kind.title(notification).pluck(:text).join, details: kind.meta(notification).presence,
        quote: notification.quote, project_id: notification.project_id, company: notification.company.name,
        unread: notification.unread?, needs_action: notification.needs_action?, count: notification.count,
        at: notification.last_occurred_at.iso8601, url: path && absolute_url(path)
      }.compact
    end

    def absolute_url(path)
      "#{Settings.protocol}://#{Settings.domain}#{path}"
    end

    def truthy?(value) = ActiveModel::Type::Boolean.new.cast(value) == true

    def requested_limit
      params[:limit].present? ? params[:limit].to_i.clamp(1, MAX_LIMIT) : DEFAULT_LIMIT
    end
  end
end
