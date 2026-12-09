# frozen_string_literal: true

module Activities
  module Inbox
    # The daily Inbox digest for people who asked for one (docs/design/agency-partners.md
    # §6.5): what arrived unread since the last one, by workspace. Stamped per person,
    # so a re-run never mails twice.
    class SendDigestsActivity < Base
      def run(_input = nil)
        sent = 0
        User.authenticatable.where(inbox_digest: true).find_each do |user|
          sent += 1 if Notifications::Digest.deliver(user)
        rescue StandardError => e
          log(:warn, "Inbox digest for user #{user.id} failed: #{e.message}")
        end
        log(:info, "Sent #{sent} inbox digests")
        { sent_count: sent }
      end
    end
  end
end
