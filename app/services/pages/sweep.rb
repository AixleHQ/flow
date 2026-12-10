# frozen_string_literal: true

module Pages
  # The pages' housekeeping (docs/design/interactive-pages.md §6.5, §6.9, §6.11): agents of
  # pages that stopped being live are stopped, agents past their page's "Suspend after" are
  # suspended, interactive reviews whose session ended for good are closed, what has not
  # reached its session yet is sent again, and what was disabled or reset more than
  # RETENTION ago is deleted.
  module Sweep
    RETENTION = 30.days

    module_function

    def call(now: Time.current)
      { stopped: stop_dead_agents, suspended: suspend_due(now), closed_reviews: close_orphaned_reviews,
        redelivered: redeliver(now), deleted_pages: delete_disabled(now), deleted_messages: delete_archived_messages(now) }
    end

    def close_orphaned_reviews
      PageReview.where(mode: "interactive", state: "open").includes(:session).count do |review|
        next false if review.session_reachable?

        Pages::Reviews.close!(review: review, user: nil, reason: "session_ended")
        true
      end
    end

    # A delivery chain gives up after Pages::DeliveryJob::MAX_ATTEMPTS and nothing else
    # starts the next one. Feedback older than the restore window has no session left to reach.
    def redeliver(now)
      undelivered = PageReviewSubmission.where(delivered_at: nil, created_at: (now - Sessions::Suspension::RESTORE_WINDOW)..)
      reviews = PageReview.where(mode: "interactive", id: undelivered.select(:page_review_id)).includes(:session)
                          .select(&:session_reachable?)
      pages = Page.live.where(chat_enabled: true, id: PageMessage.queued.select(:page_id))
      reviews.count { |review| Pages::DeliveryJob.kick("review", review.id) } +
        pages.ids.count { |id| Pages::DeliveryJob.kick("messages", id) }
    end

    def stop_dead_agents
      pages = Page.where.not(current_session_id: nil).includes(:current_session).reject(&:live?)
      pages.each { |page| Pages::Agent.stop(page) }
      pages.size
    end

    def suspend_due(now)
      Page.live.where.not(suspend_after_minutes: nil).where.not(current_session_id: nil).includes(:current_session).count do |page|
        session = page.current_session
        next false unless session&.ready? && session.ready_at
        next false if session.ready_at > now - page.suspend_after_minutes.minutes

        Pages::Agent.suspend(page)
        true
      rescue TerminalSession::InvalidStateError => e
        Rails.logger.info("[Pages::Sweep] page=#{page.id} not suspended: #{e.message}")
        false
      end
    end

    def delete_disabled(now)
      Page.with_state(:off).where(updated_at: ...(now - RETENTION)).find_each.count do |page|
        ::Shrine.storages[:store].delete_prefixed("#{page.storage_prefix}/")
        page.destroy!
        true
      end
    end

    def delete_archived_messages(now)
      PageMessage.joins(:page).where("page_messages.conversation < pages.conversation_number")
                 .where(page_messages: { created_at: ...(now - RETENTION) }).delete_all
    end
  end
end
