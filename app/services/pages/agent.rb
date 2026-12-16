# frozen_string_literal: true

module Pages
  # The page agent's session (docs/design/interactive-pages.md §6.5): an interactive
  # `agent_session` built from the setup step and run as the page's owner, started by
  # the first message, suspended and woken with the machinery every interactive session
  # has, restarted once when it fails.
  class Agent
    class Refused < StandardError; end

    # A session failure restarts the agent once; the next one pauses the page.
    RESTART_LIMIT = 1
    START_CLAIM_TTL = 2.minutes

    def self.ensure_running(page) = new(page).ensure_running
    def self.suspend(page) = new(page).suspend
    def self.stop(page) = new(page).stop
    def self.reset(page) = new(page).reset

    def initialize(page)
      @page = page
    end

    # The running (or starting, or waking) session; starts or wakes one when there is
    # none, and returns nil while another caller is starting one. Raises Refused with
    # words for the person when it cannot. A current session that failed counts against
    # RESTART_LIMIT; past it the page is paused.
    #
    # The start runs outside any transaction: the launch hands the session to the
    # container workflow at once, which must find the row committed. A cache claim
    # keeps two messages from starting two sessions.
    def ensure_running
      refusal = start_refusal
      raise Refused, refusal if refusal

      current = @page.reload.current_session
      return current if current && !current.ended?
      return nil unless Rails.cache.write(start_claim_key, true, unless_exist: true, expires_in: START_CLAIM_TTL)

      begin
        record_failure! if current&.failed?
        requeue_unanswered
        fresh = current&.suspended? && Sessions::Suspension.restorable?(current) ? wake(current) : start
        @page.update!(current_session: fresh, app_open: @page.app_open? && fresh.restored_from_session_id.present?)
      ensure
        Rails.cache.delete(start_claim_key)
      end
      Pages::Events.status(@page)
      Pages::DeliveryJob.kick("messages", @page.id)
      fresh
    end

    def suspend
      session = @page.current_session
      return unless session && Sessions::Suspension.supported?(session) && session.container_up?

      Sessions::Lifecycle.suspend(session)
      Pages::Events.status(@page)
    end

    # Ends the session for good: chat turned off, the page paused, expired or taken down.
    def stop
      session = @page.current_session
      Sessions::Lifecycle.finish(session) if session&.active?
      @page.update!(current_session: nil, app_open: false)
      Pages::Events.status(@page)
    rescue TerminalSession::InvalidStateError, AASM::InvalidTransition => e
      Rails.logger.warn("[Pages::Agent] page=#{@page.id} could not stop session=#{session&.id}: #{e.message}")
      @page.update!(current_session: nil)
    end

    # A clean conversation: the old transcript stays in Flow under its conversation
    # number, and the next message starts a fresh session (§6.5 "Reset").
    def reset
      stop
      @page.with_lock do
        @page.messages.where(state: %w[queued delivered]).update_all(state: "answered")
        @page.update!(conversation_number: @page.conversation_number + 1, session_failures: 0)
      end
      Pages::Events.state(@page)
    end

    private

    def start_claim_key = "pages:agent-start:#{@page.id}"

    def record_failure!
      failures = @page.session_failures + 1
      @page.update!(session_failures: failures, current_session: nil)
      return if failures <= RESTART_LIMIT

      pause!("The page agent's session failed twice in a row. Check its last session, then turn the page back on.")
      PageMailer.paused(@page.id).deliver_later
      raise Refused, "The page agent failed twice; the page is paused until a member turns it back on"
    end

    # A start that cannot succeed until someone changes a setting pauses the page with
    # the reason, which Flow shows on the page's screen. Without it the queued message
    # would show the chat as starting for ever.
    def refuse!(reason)
      pause!(reason)
      raise Refused, reason
    end

    def pause!(reason)
      @page.update!(state: "paused", paused_reason: reason.to_s.truncate(255))
      Pages::Events.state(@page)
    end

    # What was delivered to a session that ended without answering goes to the next one.
    def requeue_unanswered
      @page.messages.where(state: "delivered").update_all(state: "queued", delivered_at: nil)
    end

    def start_refusal
      return "This page is not live" unless @page.live?
      return "Chat is off on this page" unless @page.chat_enabled?

      Pages::Availability.refusal(@page.project)
    end

    def start
      refuse!("The page has no owner to run its agent as: turn its chat on to run it as you.") unless @page.owner
      setup = Pages::AgentSetup.for(@page)

      session = SessionService.create_and_start(
        user: @page.owner, project: @page.project, session_type: "agent_session",
        agent_type: setup.runtime, configured_agent: setup.configured_agent,
        params: {
          mode: "interactive", requested_model: setup.model, reasoning_effort: setup.reasoning_effort,
          interface: setup.interface, metadata: { "page_id" => @page.id }, resolved: setup.resources
        }
      )
      refuse!(session.errors.full_messages.to_sentence.presence || "The page agent could not start") unless session.persisted?

      session
    rescue *SessionService::PREFLIGHT_REFUSALS => e
      refuse!(e.message)
    end

    def wake(session)
      SessionService.restore(session: session, user: session.user)
    rescue TerminalSession::InvalidStateError, *SessionService::PREFLIGHT_REFUSALS => e
      Rails.logger.info("[Pages::Agent] page=#{@page.id} could not wake session=#{session.id}: #{e.message}; starting fresh")
      start
    end
  end
end
