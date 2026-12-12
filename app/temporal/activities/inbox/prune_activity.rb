# frozen_string_literal: true

module Activities
  module Inbox
    # Inbox retention (docs/design/notifications.md, "Retention"): read or archived items go
    # after 90 days, unread ones after 180, and a person's items in a company they were
    # removed from go at once — the Inbox stopped showing them on the day they left. A
    # release announcement belongs to no company and goes only with age.
    class PruneActivity < Base
      READ_RETENTION = 90.days
      UNREAD_RETENTION = 180.days
      BATCH = 5_000

      def run(_input = nil)
        now = Time.current
        handled = ::Notification.where(last_occurred_at: ...(now - READ_RETENTION))
                                .where("read_at IS NOT NULL OR archived_at IS NOT NULL")
        unread = ::Notification.where(last_occurred_at: ...(now - UNREAD_RETENTION))
        former = ::Notification.where.not(company_id: nil).where.not(
          ::CompanyMembership.not_revoked.where("company_memberships.user_id = notifications.user_id")
                             .where("company_memberships.company_id = notifications.company_id")
                             .arel.exists
        )

        counts = { handled: delete(handled), unread: delete(unread), former_members: delete(former) }
        log(:info, "Pruned notifications #{counts}")
        counts
      end

      private

      def delete(scope)
        scope.in_batches(of: BATCH).sum(&:delete_all)
      end
    end
  end
end
