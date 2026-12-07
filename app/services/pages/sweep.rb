# frozen_string_literal: true

module Pages
  # The pages' housekeeping (docs/design/interactive-pages.md §6.5, §6.11): agents of pages
  # that stopped being live are stopped, agents past their page's "Suspend after" are
  # suspended, and what was disabled or reset more than RETENTION ago is deleted.
  module Sweep
    RETENTION = 30.days

    module_function

    def call(now: Time.current)
      { stopped: stop_dead_agents, suspended: suspend_due(now), deleted_pages: delete_disabled(now),
        deleted_messages: delete_archived_messages(now) }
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
