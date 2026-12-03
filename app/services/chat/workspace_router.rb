# frozen_string_literal: true

module Chat
  # A chat message's way from its workspace to the companies that connected the
  # channel it came from (docs/design/shared-chat-workspaces.md §10); a button
  # click goes to Chat::ActionRouter instead. What concerns the workspace as a whole — a connect code, help, a command, a
  # private message — is answered once, by whichever install heard it. Then each
  # company with a trigger the message matches gets an event of its own, so the
  # message is stored only inside the companies it reached.
  module WorkspaceRouter
    module_function

    # The events published, one per company.
    def call(endpoint:, normalized:, source:, dedup_key:)
      if normalized[:event_type] == Chat::ACTION_EVENT_TYPE
        return [ ActionRouter.call(endpoint: endpoint, normalized: normalized, source: source, dedup_key: dedup_key) ].compact
      end

      heard_by = endpoint.chat_install
      return [] if heard_by.nil?

      event = event_for(heard_by, normalized, source)
      return [] if answered_once?(event)

      published = heard_by.chat_peers.active.includes(:company).filter_map do |install|
        publish_for(install, event, source, dedup_key)
      end
      Chat.answer_help(event) if published.empty?
      published
    end

    def event_for(install, normalized, source)
      TriggerEvent.new(event_type: normalized[:event_type], source: source, subject: normalized[:subject]&.to_s,
                       data: normalized[:data].deep_stringify_keys.merge("integration_id" => install.id),
                       company_id: install.company_id, project_id: install.project_id, occurred_at: Time.current)
    end

    def answered_once?(event)
      if Chat.connect_request?(event)
        Chat.answer_connect(event)
      elsif Chat.help_request?(event)
        Chat.answer_help(event)
      elsif Chat.answer_command(event)
        true
      elsif Chat.private_request?(event)
        Chat.answer_private(event)
      else
        return false
      end
      true
    end

    # The install's own copy of the event, published only when one of the
    # triggers it serves matches it. An install connected for one project reaches
    # only that project's triggers; a company-wide one reaches every project that
    # has no install of its own — those fire through their project's install, so
    # each binding fires exactly once (TriggerBinding.for_event drops the projects
    # with their own install; docs/design/shared-chat-workspaces.md §10.2). The
    # dedup key is per scope, so a company's company-wide and project installs each
    # fire while two installs of one scope collapse to a single event.
    def publish_for(install, event, source, dedup_key)
      own = event_for(install, { event_type: event.event_type, subject: event.subject, data: event.data }, source)
      bindings = TriggerBinding.for_event(own)
      return nil unless bindings.any? { |binding| binding.matches?(own.data) }

      TriggerEngine.publish(event_type: own.event_type, source: source, subject: own.subject, data: own.data,
                            company: install.company, project: install.project,
                            dedup_key: "#{dedup_key}:#{scope_key(install)}")
    end

    def scope_key(install)
      install.project_id ? "c#{install.company_id}:p#{install.project_id}" : "c#{install.company_id}"
    end
  end
end
