# frozen_string_literal: true

module WorkflowTriggers
  # How a trigger reads wherever one is listed: the triggers API, the personal
  # MCP and the project's Triggers page all describe the same trigger the same
  # way. Two record kinds behind one shape:
  #   column                                      → ColumnWorkflowBinding
  #   chat / schedule / webhook / event / tracker / pull_request / email → TriggerBinding
  class Serializer
    def self.kind(event_type)
      case event_type
      when *Chat::EVENT_TYPES then "chat"
      when TriggerBinding::SCHEDULE_EVENT_TYPE then "schedule"
      when /\Awebhook\./ then "webhook"
      when /\Atracker\./ then "tracker"
      when /\Apull_request\./ then "pull_request"
      when TriggerBinding::EMAIL_EVENT_TYPE then "email"
      else "event"
      end
    end

    def self.webhook_url(slug)
      "https://#{Settings.domain}/webhooks/in/#{slug}"
    end

    # `webhook_endpoints` is { event_type => WebhookEndpoint } for the webhook
    # bindings being serialized, so a list asks for them once (see .endpoints_for).
    def initialize(webhook_endpoints: {})
      @webhook_endpoints = webhook_endpoints
    end

    # The endpoints behind the webhook bindings among `bindings`, keyed by event type.
    def self.endpoints_for(bindings)
      event_types = bindings.map(&:event_type).grep(/\Awebhook\./)
      return {} if event_types.empty?

      WebhookEndpoint.where(project_id: bindings.map(&:project_id).uniq)
                     .where("config ->> 'event_type' IN (?)", event_types)
                     .index_by { |endpoint| endpoint.config.to_h["event_type"] }
    end

    def column(binding)
      {
        id: binding.id,
        kind: "column",
        source: "board",
        event_type: "board.column_changed",
        board_column_id: binding.board_column_id,
        column_name: binding.board_column.name,
        trigger_mode: binding.trigger_mode,
        cooldown_seconds: binding.cooldown_seconds,
        created_by: creator(binding.created_by),
        # A column binding cannot be switched off; removing it is how it stops.
        enabled: true,
        **workflow(binding.workflow)
      }
    end

    def binding(binding)
      endpoint = @webhook_endpoints[binding.event_type]
      {
        id: binding.id,
        kind: self.class.kind(binding.event_type),
        # What starts the run, for grouping: board, chat, schedule, webhook, tracker, pull_request, email or event.
        source: self.class.kind(binding.event_type),
        chat_provider: binding.chat_provider,
        # The one channel a chat trigger listens to; nil means it needs one.
        chat_channel: binding.chat_conversation && Chat::ChannelAccess.describe(binding.chat_conversation),
        event_type: binding.event_type,
        name: binding.name,
        filter_predicate: binding.chat? ? binding.filter_predicate.to_h.except("channel") : binding.filter_predicate,
        trigger_mode: binding.trigger_mode,
        subject_policy: binding.subject_policy,
        subject_column_id: binding.subject_column_id,
        subject_title_template: binding.subject_title_template,
        schedule_config: binding.schedule_config,
        cooldown_seconds: binding.cooldown_seconds,
        status_reporting: binding.status_reporting.to_s,
        clickable_by: binding.clickable_by.to_s,
        lock_buttons: binding.lock_buttons,
        project_tracker_id: binding.project_tracker_id,
        repository_id: binding.repository_id,
        aixle_changes: binding.aixle_changes,
        copy_attachments: binding.copy_attachments,
        verification_strategy: endpoint&.verification_strategy&.to_s,
        webhook_url: endpoint && self.class.webhook_url(endpoint.slug),
        email_inbox: binding.email? ? email_inbox(binding.email_inbox) : nil,
        created_by: creator(binding.created_by),
        run_as_team: binding.run_as_team && { id: binding.run_as_team.id, name: binding.run_as_team.name },
        enabled: binding.enabled,
        **workflow(binding.workflow)
      }
    end

    def email_inbox(inbox)
      return nil unless inbox

      { id: inbox.id, address: inbox.address, address_name: inbox.address_name, sender_policy: inbox.sender_policy.to_s,
        allowed_senders: Array(inbox.allowed_senders), sender_name: inbox.sender_name,
        replies_paused: inbox.replies_paused? }
    end

    private

    # Who a trigger runs as. nil for rows created before the creator was
    # recorded (and for a deleted account, whose reference is nullified) — the
    # UI shows those as "Unknown" and an unattended fire is skipped.
    def creator(user)
      return nil unless user

      { id: user.id, name: user.name }
    end

    def workflow(workflow)
      { workflow_id: workflow&.id, workflow_name: workflow&.name }
    end
  end
end
