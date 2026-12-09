# frozen_string_literal: true

module Pages
  # A member's change to a page's settings (docs/design/interactive-pages.md §6.6), the
  # same from Flow and from the personal MCP. Whoever turns the chat on becomes the page's
  # owner, whose subscription the page agent runs on. A page that stops being live or
  # loses its chat stops its agent; one that can answer again gets the messages that
  # waited, and open page screens hear of every change.
  module PageSettings
    module_function

    # The steps a page agent may take its setup from: those of the project's live workflows.
    def steps(project)
      Step.not_deleted.joins(:workflow).merge(Workflow.active.not_drafts.for_project(project))
    end

    def update(page, attrs)
      attrs = attrs.to_h.stringify_keys
      attrs.merge!("session_failures" => 0, "paused_reason" => nil) if attrs["state"].to_s == "enabled"
      return false unless page.update(attrs)

      settle(page)
      true
    end

    def chat!(page, enabled:, user:, setup_step: page.setup_step)
      if enabled
        attrs = { chat_enabled: true, chat_enabled_via: "person", setup_step: setup_step, owner: user, session_failures: 0 }
        attrs.merge!(state: "enabled", paused_reason: nil) if page.paused?
        page.update!(attrs)
      else
        page.update!(chat_enabled: false)
      end
      settle(page)
    end

    def settle(page)
      if page.live? && page.chat_enabled?
        Pages::DeliveryJob.kick("messages", page.id) if page.messages.queued.exists?
      else
        Pages::Agent.stop(page)
      end
      Pages::Events.state(page)
    end
  end
end
