# frozen_string_literal: true

module Notifications
  # One email a day of what reached a person's Inbox unread since the last one
  # (docs/design/agency-partners.md §6.5), for someone in too many workspaces to
  # keep the Inbox open. Off unless the person turns it on.
  module Digest
    MAX_ITEMS = 50

    module_function

    # Returns whether a mail went out.
    def deliver(user, now: Time.current)
      since = user.inbox_digest_sent_at || 1.day.ago(now)
      items = Inbox.visible(user).unread.where(last_occurred_at: since..now).includes(:company)
                   .order(last_occurred_at: :desc).limit(MAX_ITEMS).to_a
      user.update_column(:inbox_digest_sent_at, now)
      return false if items.empty?

      NotificationDigestMailer.daily(user, items.map { |item| line(item) }).deliver_now
      true
    end

    def line(notification)
      { company: notification.company&.name || "Aixle Flow",
        text: notification.kind_definition.title(notification).map { |part| part[:text] }.join }
    end
  end
end
