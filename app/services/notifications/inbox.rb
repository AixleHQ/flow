# frozen_string_literal: true

module Notifications
  # What a person's Inbox shows. An item stays stored when its reader leaves a company or loses a
  # project, but it is not shown: visibility is checked on every read, like every other page.
  module Inbox
    TABS = %w[all unread needs_action].freeze
    COUNT_CAP = 99

    module_function

    # `company_ids` narrows the workspaces to the ones a credential reaches (the
    # client API's grant); an item that belongs to no workspace stays.
    def visible(user, company_ids: nil)
      own = Notification.active.where(user_id: user.id, kind: Registry.keys)
      mine = own.where(company_id: user.company_memberships.active.select(:company_id))
      mine = mine.where(company_id: company_ids) unless company_ids.nil?
      mine.where(project_id: nil).or(mine.where(project_id: Project.for_user(user).select(:id)))
          .or(own.where(company_id: nil))
    end

    def filtered(user, tab: "all", company_id: nil, project_id: nil, company_ids: nil)
      scope = visible(user, company_ids: company_ids)
      scope = scope.unread if tab == "unread"
      scope = scope.open_actions if tab == "needs_action"
      scope = scope.where(company_id: company_id) if company_id.present?
      scope = scope.where(project_id: project_id) if project_id.present?
      scope.recent_first
    end

    # Capped: the sidebar shows "99+" past it, and a capped count never scans a long backlog.
    def unread_count(user, company_ids: nil)
      visible(user, company_ids: company_ids).unread.limit(COUNT_CAP + 1).count
    end

    def needs_action_count(user, company_ids: nil)
      visible(user, company_ids: company_ids).open_actions.limit(COUNT_CAP + 1).count
    end

    def mark_all_read(user, company_id: nil, project_id: nil)
      now = Time.current
      changed = filtered(user, company_id: company_id, project_id: project_id).unread.unscope(:order)
                                                                             .update_all(read_at: now, updated_at: now)
      Notifications.broadcast([ user.id ]) if changed.positive?
      changed
    end

    def preload_quotes(notifications)
      notifications.group_by(&:kind_definition).each do |kind, items|
        quotes = kind.quotes(items)
        items.each { |item| item.quote = quotes[item.id] }
      end
      notifications
    end

    # The companies and projects the filters offer: the ones the person can see items from.
    def filter_options(user)
      scope = visible(user).unscope(:order)
      company_ids = scope.distinct.pluck(:company_id)
      project_ids = scope.where.not(project_id: nil).distinct.pluck(:project_id)
      {
        companies: Company.where(id: company_ids).order(:name).map { |c| { id: c.id, name: c.name } },
        projects: Project.where(id: project_ids).order(:name).map { |p| { id: p.id, name: p.name, company_id: p.company_id } }
      }
    end
  end
end
