# frozen_string_literal: true

module WorkflowTriggers
  # Creates a workflow trigger of any kind. One home for what the triggers API,
  # the personal MCP and the template installer all do:
  #   column                                      → ColumnWorkflowBinding
  #   chat / schedule / webhook / event / tracker / pull_request / email → TriggerBinding
  #   (+ WebhookEndpoint for webhook, + EmailInbox for email)
  #
  # `slack` is the chat kind's name from before Teams: a chat trigger for Slack.
  #
  # Callers serialize the result themselves; the web and MCP surfaces format it
  # differently. ActiveRecord::RecordInvalid and Temporalio::Error (a schedule
  # reconciles onto Temporal after commit) propagate to the caller.
  class Creator
    KINDS = %w[column chat schedule webhook event tracker pull_request email].freeze
    EMAIL_KEYS = %i[address_prefix sender_policy allowed_senders sender_name].freeze

    BoardMissingError = Class.new(StandardError)
    UnsupportedKindError = Class.new(StandardError)

    Result = Struct.new(:kind, :trigger, :webhook_endpoint, keyword_init: true)

    BINDING_KEYS = %i[name trigger_mode enabled cooldown_seconds status_reporting subject_policy
                      subject_column_id subject_title_template filter_predicate schedule_config
                      project_tracker_id repository_id aixle_changes copy_attachments chat_channel_id
                      run_as_team_id clickable_by lock_buttons].freeze

    def self.call(...) = new(...).call

    # @param attributes [Hash] the trigger's fields; column triggers read
    #   board_column_id / trigger_mode / cooldown_seconds, webhooks also read
    #   verification_strategy / secret, kind=event reads event_type, kind=email
    #   reads `email` (address_prefix / sender_policy / allowed_senders / sender_name).
    def initialize(project:, workflow:, user:, kind:, attributes: {})
      @project = project
      @workflow = workflow
      @user = user
      @kind = kind.to_s
      @attributes = attributes.to_h.symbolize_keys
    end

    def call
      case @kind
      when "column" then create_column_trigger
      when "webhook" then create_webhook_trigger
      when "email" then create_email_trigger
      when "chat", "schedule", "event", "tracker", "pull_request" then Result.new(kind: @kind, trigger: create_binding!(event_type))
      else raise UnsupportedKindError, "Unsupported trigger kind: #{@kind}"
      end
    end

    private

    def create_column_trigger
      board = @project.board
      raise BoardMissingError unless board

      column = board.board_columns.find(@attributes[:board_column_id])
      trigger = ColumnWorkflowBinding.create!(
        board_column: column,
        workflow: @workflow,
        created_by: @user,
        trigger_mode: @attributes[:trigger_mode].presence || "auto",
        cooldown_seconds: @attributes[:cooldown_seconds].presence || 5
      )
      Result.new(kind: "column", trigger: trigger)
    end

    # One transaction so a rejected binding (the auto-run rule rejects most first
    # attempts) doesn't leave an orphan endpoint behind on every retry.
    def create_webhook_trigger
      ActiveRecord::Base.transaction do
        endpoint = WebhookEndpoint.create_for_trigger!(
          project: @project, created_by: @user,
          verification_strategy: @attributes[:verification_strategy], secret: @attributes[:secret]
        )
        Result.new(kind: "webhook", trigger: create_binding!(endpoint.config["event_type"]), webhook_endpoint: endpoint)
      end
    end

    # One transaction for the same reason as a webhook's endpoint: a refused
    # binding must not leave an address behind.
    def create_email_trigger
      raise UnsupportedKindError, "Inbound email is not set up on this deployment" unless EmailTriggers::Config.configured?

      ActiveRecord::Base.transaction do
        settings = @attributes[:email].to_h.symbolize_keys.slice(*EMAIL_KEYS)
        inbox = @project.email_inboxes.create!(
          settings.except(:address_prefix).merge(
            created_by: @user, address_prefix: settings[:address_prefix].presence || @attributes[:name].presence || @workflow.name
          )
        )
        Result.new(kind: "email", trigger: create_binding!(TriggerBinding::EMAIL_EVENT_TYPE, email_inbox: inbox))
      end
    end

    def create_binding!(binding_event_type, **extra)
      @workflow.trigger_bindings.build(
        binding_attributes.merge(project: @project, created_by: @user, event_type: binding_event_type, **extra)
      ).tap(&:save_checking_chat!)
    end

    def event_type
      case @kind
      when "chat" then chat_event_type
      when "schedule" then "schedule.fired"
      # No default: falling through to webhook.received would build a webhook
      # trigger. The binding validates the tracker and pull-request event types.
      when "tracker", "pull_request" then @attributes[:event_type].to_s
      else @attributes[:event_type].to_s.presence || "webhook.received"
      end
    end

    # A message mentioning the bot (chat.message, the default) or a click on a
    # button an agent posted (chat.action).
    def chat_event_type
      given = @attributes[:event_type].to_s
      return Chat::EVENT_TYPE if given.blank?
      return given if Chat::EVENT_TYPES.include?(given)

      raise UnsupportedKindError, "A chat trigger's event_type is one of #{Chat::EVENT_TYPES.join(', ')}"
    end

    # A tracker or pull-request trigger given a column for its tasks defaults to
    # reusing the task already linked to the issue or pull request
    # (docs/design/task-tracker-integrations.md §6.4).
    def binding_attributes
      attributes = @attributes.slice(*BINDING_KEYS)
      if %w[tracker pull_request email].include?(@kind) && attributes[:subject_policy].blank? && attributes[:subject_column_id].present?
        attributes[:subject_policy] = "find_or_create_task"
      end
      @kind == "chat" ? chat_attributes(attributes) : attributes
    end

    # The messenger is a condition like any other, so a chat trigger matches its
    # own provider's messages only. A new one follows its run with a status card
    # unless the caller asked for less (docs/design/teams-integration.md §8.2).
    def chat_attributes(attributes)
      provider = @attributes[:chat_provider].presence
      filter = attributes[:filter_predicate].to_h.stringify_keys
      attributes[:filter_predicate] = provider ? filter.merge("provider" => provider.to_s) : filter
      attributes[:status_reporting] ||= "lifecycle"
      attributes
    end
  end
end
