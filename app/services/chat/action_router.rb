# frozen_string_literal: true

module Chat
  # A click on a button an agent posted, on its way to a run
  # (docs/design/chat-button-triggers.md). Unlike a message, a click does not
  # fan out to every company in the channel: it reaches only the project whose
  # run posted the message, so a trigger elsewhere can never catch another
  # company's buttons or read their values. Whoever clicked hears why nothing
  # happened; the channel hears nothing.
  module ActionRouter
    NOT_CONNECTED = "This button isn't connected to a workflow, so the click did nothing."
    NOT_ALLOWED = "Only members of the project behind this message can use its buttons."
    NOT_NAMED = "Only the people this button was set up for can use it."
    NOT_STARTED = "No run started from this click."

    module_function

    # The published event, or nil when the click started nothing.
    def call(endpoint:, normalized:, source:, dedup_key:)
      heard_by = endpoint.chat_install
      return nil if heard_by.nil?

      message = posted_message(heard_by, normalized[:data])
      install = message && install_for(heard_by, message.project)
      return nil if install.nil?

      event = event_for(install, message, normalized, source)
      provider = Chat.provider_for(event)
      candidates = TriggerBinding.for_event(event).select { |binding| binding.matches_action?(event.data) }
      if candidates.empty?
        provider.answer_click(event, NOT_CONNECTED) unless provider.link_button?(normalized[:message], event.data["action"])
        return nil
      end
      allowed = candidates.select { |binding| binding.clicker_allowed?(event.data) }
      return refuse(event, candidates, provider) if allowed.empty?

      decide(event, message, allowed, normalized, provider, "#{dedup_key}:c#{install.company_id}")
    end

    # The message the click was on, when a run posted it.
    def posted_message(install, data)
      conversation = ChatConversation.in_workspace_of(install.id).find_by(external_id: data["channel"].to_s)
      return nil if conversation.nil?

      message = ChatMessage.includes(:project, :workflow_run).find_by(chat_conversation: conversation, message_id: data["message_id"].to_s)
      message if message&.project && message.project.company_id == message.company_id
    end

    # The install of the message's company in this workspace that the project may use.
    def install_for(heard_by, project)
      heard_by.chat_peers.active.merge(Integration.visible_for_project(project)).order(:project_id, :id).first
    end

    def event_for(install, message, normalized, source)
      run = message.workflow_run
      origin = run && { "workflow_run_id" => run.id, "workflow" => run.workflow&.name, "task_number" => run.board_task&.number }.compact
      data = normalized[:data].deep_stringify_keys.merge("integration_id" => install.id, "origin" => origin).compact
      TriggerEvent.new(event_type: normalized[:event_type], source: source, subject: normalized[:subject]&.to_s, data: data,
                       company_id: message.company_id, project_id: message.project_id, board_task_id: run&.board_task_id,
                       occurred_at: Time.current)
    end

    def refuse(event, candidates, provider)
      url = candidates.any? { |binding| binding.link_may_admit?(event.data) } && provider.account_link_url(event)
      provider.answer_click(event, url ? link_prompt(url, provider) : refusal(event, candidates))
      nil
    end

    def link_prompt(url, provider)
      "Link your Aixle account to use this button: #{provider.link(url, 'link my Aixle account')}."
    end

    def refusal(event, candidates)
      candidates.any? { |binding| binding.names_clicker?(event.data) } ? NOT_ALLOWED : NOT_NAMED
    end

    # With buttons that close on the first click, the block is taken before the
    # run starts and given back if none did, so a second click can still decide.
    # A retried delivery of the same click finds its own claim and goes on.
    def decide(event, message, bindings, normalized, provider, dedup_key)
      data = event.data
      block_id = data.dig("action", "block_id").to_s
      lock = bindings.any?(&:lock_buttons?) && block_id.present?
      decision = { "action" => data.dig("action", "id"), "label" => data.dig("action", "label"),
                   "by" => data.dig("actor", "id"), "click" => data.dig("action", "clicked_at"),
                   "at" => Time.current.iso8601 }.compact
      if lock && !message.claim_decision!(block_id, decision) && !same_click?(message.decision(block_id), decision)
        provider.answer_click(event, already_decided(message.decision(block_id), provider))
        return nil
      end

      published = publish(event, dedup_key)
      run = started_run(published)
      if run.nil? && !waiting?(published)
        message.release_decision!(block_id) if lock
        provider.answer_click(event, NOT_STARTED)
        return published
      end

      settle(event, message, block_id, decision.merge(run_fields(run)), normalized, provider) if lock
      published
    end

    def same_click?(taken, decision)
      taken.present? && decision["click"].present? && taken["click"] == decision["click"] && taken["by"] == decision["by"]
    end

    def publish(event, dedup_key)
      TriggerEngine.publish(event_type: event.event_type, source: event.source, subject: event.subject, data: event.data,
                            company: event.company, project: event.project, board_task: event.board_task,
                            dedup_key: dedup_key)
    end

    def started_run(event)
      event && TriggerDispatch.where(trigger_event_id: event.id).where.not(workflow_run_id: nil).order(:id).first&.workflow_run
    end

    # Left for the relay: the run may still start.
    def waiting?(event)
      event.present? && event.reload.relay_state != "dispatched"
    end

    def run_fields(run)
      run ? { "run_id" => run.id, "url" => Chat::RunFailure.url(run) } : {}
    end

    def settle(event, message, block_id, decision, normalized, provider)
      message.update_columns(decisions: message.decisions.to_h.merge(block_id => decision))
      provider.record_decision(event, normalized[:message], decision)
      true
    end

    def already_decided(decision, provider)
      return "Someone already used these buttons." if decision.nil?

      who = provider.mention({ "id" => decision["by"] }) || "Someone"
      "#{who} already chose *#{provider.escape(decision['label'] || decision['action'])}* here."
    end
  end
end
