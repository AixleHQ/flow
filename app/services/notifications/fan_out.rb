# frozen_string_literal: true

module Notifications
  # Turns one published event into Inbox items: the kind's recipients, less the person who
  # caused it, anyone who cannot see the company or the project, anyone who turned the kind
  # off, and anyone who muted the project or the whole workspace (unless the kind passes a mute).
  class FanOut
    def self.call(payload) = new(payload).call

    def initialize(payload)
      @payload = payload
    end

    def call
      event = Event.load(@payload)
      return [] unless event

      kind = Registry.fetch(event.kind)
      return [] unless kind.relevant?(event)

      user_ids = recipients(kind, event)
      return [] if user_ids.empty?

      params = kind.params(event).compact.deep_stringify_keys
      group_key = kind.group_key(event)
      bumped = group_key ? bump(user_ids, event, params, group_key) : []
      recipients_left = User.where(id: user_ids - bumped.map(&:user_id))
      created = recipients_left.filter_map { |user| deliver(kind, event, user, params, group_key) }
      delivered = bumped + created
      Notifications.broadcast(delivered.map(&:user_id))
      delivered
    end

    private

    def recipients(kind, event)
      ids = Array(kind.recipient_ids(event)).compact.map(&:to_i).uniq - [ event.actor_id ]
      return [] if ids.empty?

      ids = User.authenticatable.where(id: ids).pluck(:id)
      ids = CompanyMembership.active.where(company_id: event.company.id, user_id: ids).pluck(:user_id)
      ids = event.project.accessible_user_ids(ids).to_a if event.project
      ids - turned_off(kind, ids) - muted(kind, event, ids)
    end

    def turned_off(kind, ids)
      overrides = NotificationPreference.where(user_id: ids, kind: kind.key).pluck(:user_id, :enabled).to_h
      ids.reject { |id| overrides.fetch(id, kind.default_enabled) }
    end

    def muted(kind, event, ids)
      return [] if kind.passes_mute?

      muted = NotificationCompanyMute.where(company_id: event.company.id, user_id: ids).pluck(:user_id)
      return muted if event.project.nil?

      muted | NotificationProjectMute.where(project_id: event.project.id, user_id: ids).pluck(:user_id)
    end

    # Another job may open the group between `bump` and the insert: the unique index refuses
    # the second open item, and this one is bumped into it instead.
    def deliver(kind, event, user, params, group_key)
      create(kind, event, user, params, group_key)
    rescue ActiveRecord::RecordNotUnique
      group_key && bump([ user.id ], event, params, group_key).first
    end

    def bump(user_ids, event, params, group_key)
      open = Notification.active.unread.where(user_id: user_ids, group_key: group_key).to_a
      return [] if open.empty?

      now = Time.current
      latest = Notification.new(subject: event.subject, actor: event.actor)
      Notification.where(id: open.map(&:id)).update_all(
        [ "count = count + 1, params = params || ?::jsonb, last_occurred_at = ?, updated_at = ?, " \
          "subject_type = ?, subject_id = ?, actor_id = ?, resolved_at = NULL",
          params.to_json, now, now, latest.subject_type, latest.subject_id, latest.actor_id ]
      )
      open
    end

    def create(kind, event, user, params, group_key)
      Notification.create!(user: user, company: event.company, project: event.project, kind: kind.key,
                           subject: event.subject, actor: event.actor, params: params, group_key: group_key,
                           last_occurred_at: Time.current)
    end
  end
end
