# frozen_string_literal: true

# In-app notifications (docs/design/notifications.md). Producers call `publish` from the seam
# where something happened; the fan-out job decides who gets an Inbox item.
module Notifications
  module_function

  # Never raises into the caller, except for a kind that does not exist (a code bug).
  # The job is enqueued once every open transaction has committed, so a rolled-back change
  # notifies nobody. `data` holds ids and labels known only now (who was assigned, which
  # comment); it must not hold secrets or run output.
  def publish(kind, subject: nil, project: nil, company: nil, actor: nil, **data)
    key = Registry.fetch(kind).key
    company ||= project&.company
    raise ArgumentError, "a notification needs a company or a project" unless company

    payload = {
      "kind" => key,
      "subject_type" => subject&.class&.polymorphic_name, "subject_id" => subject&.id,
      "project_id" => project&.id, "company_id" => company.id,
      "actor_id" => actor.is_a?(User) ? actor.id : nil,
      "data" => data.deep_stringify_keys
    }
    ActiveRecord.after_all_transactions_commit { FanOutJob.perform_later(payload) }
  rescue Registry::UnknownKind
    raise
  rescue StandardError => e
    report(e, "publish #{kind}")
  end

  # Marks the open items about `subject` as handled. `by` is the person who handled it, or the
  # name of someone with no account here.
  def resolve(kinds, subject:, by: nil, resolution: nil)
    scope = Notification.where(kind: Array(kinds).map(&:to_s), subject: subject, resolved_at: nil)
    user_ids = scope.distinct.pluck(:user_id)
    return if user_ids.empty?

    now = Time.current
    extra = { resolved_by: by.is_a?(String) ? by : by&.name, resolution: resolution }.compact
    scope.update_all([ "resolved_at = ?, updated_at = ?, params = params || ?::jsonb", now, now, extra.to_json ])
    broadcast(user_ids)
  rescue StandardError => e
    report(e, "resolve #{Array(kinds).join(',')}")
  end

  # A person opened the page of these records: what the Inbox said about them is read.
  def mark_read(user, *subjects)
    return unless user

    subjects = subjects.compact
    return if subjects.empty?

    now = Time.current
    changed = Notification.where(user_id: user.id, read_at: nil, subject: subjects)
                          .update_all(read_at: now, updated_at: now)
    broadcast([ user.id ]) if changed.positive?
  rescue StandardError => e
    report(e, "mark_read")
  end

  # `subject` is being deleted: its items would open a page that no longer exists.
  def forget(subject)
    scope = Notification.where(subject: subject)
    user_ids = scope.distinct.pluck(:user_id)
    return if user_ids.empty?

    scope.delete_all
    broadcast(user_ids)
  end

  def stream_for(user) = [ user, :inbox ]

  def broadcast(user_ids)
    ActiveRecord.after_all_transactions_commit do
      User.where(id: user_ids).find_each { |user| InertiaCable.broadcast(stream_for(user), { type: "refresh" }) }
    end
  end

  def report(error, what)
    Rails.logger.error("[Notifications] #{what} failed: #{error.class}: #{error.message}")
    Rails.error.report(error, handled: true, context: { notifications: what })
  end
end
