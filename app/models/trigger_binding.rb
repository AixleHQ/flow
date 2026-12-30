# frozen_string_literal: true

# Generalized "events matching X start workflow Y" rule for event sources beyond
# the two legacy ones (column moves, task gates). A binding is matched against a
# TriggerEvent by (project, event_type, enabled) plus JSONB containment of
# filter_predicate within the event data.
class TriggerBinding < ApplicationRecord
  include AnalyticsTracked

  after_create_commit { report_analytics("workflow_edited", change: "trigger") }

  extend Enumerize

  belongs_to :project
  belongs_to :workflow
  belongs_to :created_by, class_name: "User", optional: true
  # Set: the trigger runs as one of this team's members, picked per run; created_by
  # stays its author and becomes Runs as again when the team is cleared.
  belongs_to :run_as_team, class_name: "ProjectTeam", optional: true, inverse_of: :trigger_bindings
  # subject_policy = create_task → the new card is created in this column.
  belongs_to :subject_column, class_name: "BoardColumn", optional: true
  # tracker.* events only: the tracker this binding listens to; none means any
  # tracker in the project (what a migration between trackers wants).
  belongs_to :project_tracker, optional: true
  # pull_request.* events only: the repository this binding listens to; none
  # means any repository of the project on a code host.
  belongs_to :repository, optional: true
  # chat.message and chat.action only: the one channel the trigger listens to. It must be
  # connected to the trigger's company (docs/design/shared-chat-workspaces.md §9).
  belongs_to :chat_conversation, optional: true
  # email.received only: the address the trigger listens on (docs/design/email-triggers.md).
  belongs_to :email_inbox, optional: true
  # What the API and MCP call it: a connected chat channel.
  alias_attribute :chat_channel_id, :chat_conversation_id

  enumerize :trigger_mode, in: %i[auto manual], default: :auto, predicates: true
  # What board task (if any) a run from this trigger is about. See TriggerEngine.
  enumerize :subject_policy, in: %i[none existing_task create_task find_or_create_task],
    default: :none, predicates: { prefix: true }
  # What a tracker binding does with a change Aixle itself made
  # (docs/design/task-tracker-integrations.md §6.6).
  enumerize :aixle_changes, in: %i[ignore other_workflows always], default: :ignore
  # What a run this trigger started tells the place it came from: nothing, that
  # it failed (a comment on the issue, a message in the thread), or — chat
  # only — a status card that follows the run (docs/design/teams-integration.md §8.2).
  enumerize :status_reporting, in: %i[none failures lifecycle], default: :failures
  # chat.action only (docs/design/chat-button-triggers.md): who may start a run
  # with a click. A button usually stands for a decision, so by default only
  # people whose linked account can open the project. `lock_buttons` closes a
  # button block on its first click that starts a run.
  enumerize :clickable_by, in: %i[project_members anyone], default: :project_members
  # The chat.action fields that say who clicked; the others describe the button.
  CLICKER_FIELDS = %w[aixle_user_id actor user].freeze

  TRACKER_EVENT_PREFIX = "tracker."
  TRACKER_SOURCE = "tracker"
  PULL_REQUEST_EVENT_PREFIX = "pull_request."

  WEBHOOK_EVENT_PREFIX = "webhook."
  # Events Aixle raises about its own runs (ProjectTeams::QuotaEvent).
  RUN_EVENT_PREFIX = "workflow_run."
  RUN_EVENT_SOURCE = "aixle.workflow_run"
  SCHEDULE_EVENT_TYPE = "schedule.fired"
  EMAIL_EVENT_TYPE = "email.received"

  # Where a chat message came from. The trigger's channel says that, so its
  # conditions may not.
  CHAT_ROUTING_KEYS = %w[channel conversation workspace team integration_id subject service_url].freeze

  validates :event_type, presence: true
  validates :cooldown_seconds, numericality: { greater_than_or_equal_to: 0 }
  validate :workflow_accessible_from_project
  validate :create_task_requires_column
  validates :subject_column_id, tenant_ids: { model: BoardColumn, error_on: :subject_column },
                                if: -> { subject_column_id.present? && project }
  validate :schedule_requires_cron
  validate :workflow_supports_auto_run
  validate :chat_command_not_reserved
  validate :chat_provider_named, if: :chat?
  validate :chat_action_named, if: :chat_action?
  validates :status_reporting, inclusion: { in: %w[none failures], message: "lifecycle is for chat triggers" },
                               unless: :chat?
  before_validation :normalize_chat_trigger
  before_validation :normalize_schedule_config, if: :schedule?
  validate :chat_conditions_name_no_place, if: -> { chat? && will_save_change_to_filter_predicate? }
  validate :chat_channel_usable, if: -> { chat? && (enabled? || chat_conversation_id.present?) }
  before_save :mirror_chat_channel, if: :chat?
  validate :project_tracker_in_project, if: :project_tracker_id?
  # Only a reassignment is checked: a creator who later left the project must
  # not make every other save of the trigger fail.
  validate :run_as_can_own_runs, if: -> { persisted? && will_save_change_to_created_by_id? }
  validate :run_as_team_in_project, if: -> { run_as_team_id.present? && will_save_change_to_run_as_team_id? }
  validate :tracker_event_type_known, if: :tracker_event?
  validate :pull_request_event_type_known, if: :pull_request_event?
  validate :repository_in_project, if: -> { repository_id.present? && will_save_change_to_repository_id? }
  validates :repository_id, absence: { message: "is only for pull-request triggers" }, unless: :pull_request_event?
  validate :email_inbox_in_project, if: :email?
  validates :email_inbox_id, absence: { message: "is only for email triggers" }, unless: :email?
  validate :tracker_binding_not_duplicated, if: -> {
    tracker_event? && (new_record? || will_save_change_to_filter_predicate? || will_save_change_to_project_tracker_id?)
  }

  scope :active, -> { where(enabled: true) }
  # Match an event to bindings. Project-scoped events (column/webhook/schedule)
  # match bindings in that project; company-scoped events (chat — one workspace
  # serves every project of the company) fan out to bindings across all the
  # company's projects.
  scope :for_event, ->(event) {
    # A generic webhook names its own event type, so without this a sender could
    # present itself as a tracker or chat event.
    next none if event.event_type.to_s.start_with?(TRACKER_EVENT_PREFIX) && event.source != TRACKER_SOURCE
    next none if event.event_type.to_s.start_with?(PULL_REQUEST_EVENT_PREFIX) && event.source != PullRequests::EventPipeline::SOURCE
    next none if event.event_type.to_s.start_with?(RUN_EVENT_PREFIX) && event.source != RUN_EVENT_SOURCE
    next none if Chat.event?(event) && Chat.provider_for(event).nil?
    next none if event.event_type.to_s == EMAIL_EVENT_TYPE && event.source != EmailTriggers::TriggerSupport::SOURCE

    rel = active.where(event_type: event.event_type)
                .joins(:workflow).merge(Workflow.active)
    rel = rel.merge(listening_in(event)) if Chat.event?(event)
    rel = rel.where(email_inbox_id: event.data.to_h.dig("email", "inbox_id")) if event.event_type.to_s == EMAIL_EVENT_TYPE
    if event.project_id
      rel.where(project_id: event.project_id)
    elsif event.company_id
      scope = rel.where(project_id: Project.where(company_id: event.company_id).select(:id))
      Chat.event?(event) ? scope.where.not(project_id: chat_project_installs(event)) : scope
    else
      none
    end
  }

  # A schedule trigger is reconciled onto its Temporal Schedule synchronously
  # (inline, in the request) whenever it is created/updated, and removed on
  # destroy — so a scheduling failure surfaces immediately instead of being
  # silently lost by a dropped background job. The worker-boot sync
  # (ScheduleReconciler.reconcile_all) is the durable backstop. Skipped when
  # Temporal is off (e.g. test) so a save never spins up a Temporal client.
  #
  # A binding created disabled has no Temporal schedule to reconcile, so its
  # create is skipped: template installs create every trigger disabled, and
  # must not depend on Temporal being reachable.
  after_commit :reconcile_schedule, on: %i[create update], if: :schedule_needs_reconcile?
  after_commit :remove_schedule, on: :destroy, if: :reconcile_schedule?
  after_commit :ensure_tracker_event_delivery, on: %i[create update], if: -> { tracker_event? && enabled? }
  after_commit :ensure_pull_request_event_delivery, on: %i[create update], if: -> { pull_request_event? && enabled? }
  # A webhook trigger's endpoint is found by its event type, not by a key, so
  # nothing else turns it off: removing the trigger would leave its URL live.
  after_destroy_commit :disable_webhook_endpoint, if: :webhook?
  # The address is the trigger's own; nothing else would ever turn it off.
  after_destroy_commit :destroy_unused_email_inbox, if: :email?

  def schedule?
    event_type == SCHEDULE_EVENT_TYPE
  end

  # A schedule that starts no run while one it started is still going (pending,
  # running or paused): the tick is recorded as a skipped dispatch.
  def skip_while_running?
    schedule? && schedule_config["skip_while_running"] == true
  end

  def self.chat_not_connected(label)
    "#{label} is not connected for this project. Connect it on the Integrations page first — " \
      "until then no message can reach this trigger."
  end

  def chat?
    Chat::EVENT_TYPES.include?(event_type)
  end

  # Starts on a click on a button an agent posted, not on a message.
  def chat_action?
    event_type == Chat::ACTION_EVENT_TYPE
  end

  # The messenger a chat trigger listens to: the `provider` condition every
  # `chat.message` trigger carries.
  def chat_provider
    return nil unless chat?

    filter_predicate.to_h["provider"].presence
  end

  # Points a `chat.message` trigger at another messenger, keeping its other conditions.
  # A channel id means nothing to another messenger, so it is dropped.
  def assign_chat_provider(key)
    return if key.blank? || !chat?

    filter = filter_predicate.to_h
    if chat_provider.present? && chat_provider != key.to_s
      filter = filter.except("channel")
      self.chat_conversation = nil
    end
    self.filter_predicate = filter.merge("provider" => key.to_s)
  end

  # The chat bindings an event from this conversation may start: bound to it, and
  # only where a connection to the channel serves the binding's project — the
  # project's own connection, or a company-wide one
  # (docs/design/shared-chat-workspaces.md §10.2).
  # A chat message heard by a company-wide install does not reach a project that
  # runs its own active install of the same workspace: that install publishes the
  # project's own copy of the message, so each binding fires exactly once
  # (docs/design/shared-chat-workspaces.md §10.2).
  def self.chat_project_installs(event)
    heard = Integration.find_by(id: event.data.to_h["integration_id"])
    return Project.none if heard.nil? || heard.chat_workspace_id.nil? || heard.project_id.present?

    Integration.active.where(chat_workspace_id: heard.chat_workspace_id, provider: heard.provider,
                             company_id: event.company_id).where.not(project_id: nil).select(:project_id)
  end

  def self.listening_in(event)
    data = event.data.to_h
    conversations = ChatConversation.in_workspace_of(data["integration_id"]).where(external_id: data["channel"].to_s)
    where(chat_conversation_id: conversations.select(:id))
      .where(<<~SQL.squish)
        EXISTS (SELECT 1 FROM chat_channel_connections connections
                JOIN projects ON projects.company_id = connections.company_id
                WHERE connections.chat_conversation_id = trigger_bindings.chat_conversation_id
                  AND projects.id = trigger_bindings.project_id
                  AND (connections.project_id IS NULL OR connections.project_id = trigger_bindings.project_id))
      SQL
  end

  # Switches off the chat triggers among `scope` and drops their channel: what
  # removing a connection, a workspace or a project's company leaves behind.
  def self.release_chat_channels!(scope)
    scope.where(event_type: Chat::EVENT_TYPES).where.not(chat_conversation_id: nil)
         .update_all([ "enabled = FALSE, chat_conversation_id = NULL, filter_predicate = filter_predicate - 'channel', " \
                       "updated_at = ?", Time.current ])
  end

  def self.chat_routing_key?(key)
    CHAT_ROUTING_KEYS.any? { |root| key.to_s == root || key.to_s.start_with?("#{root}.") }
  end

  # Could this chat trigger be switched on as it stands?
  def chat_channel_usable?
    chat_channel_problem.nil?
  end

  # save! for a person creating or editing a trigger: refuses to create or switch
  # on a chat trigger while the company has not connected its messenger. Not a
  # validation, so a workspace disconnected later does not make every other save
  # of the triggers it served fail.
  def save_checking_chat!
    normalize_chat_trigger
    if chat? && enabled? && (new_record? || enabled_changed? || chat_provider_changed?) && !chat_connected?
      valid? # report the binding's other problems alongside this one
      errors.add(:base, self.class.chat_not_connected(Chat.provider(chat_provider)&.label || "The messenger"))
      raise ActiveRecord::RecordInvalid, self
    end

    save!
  end

  # May this binding start its workflow right now? Off, or bound to a deleted
  # workflow, it may not — whatever still calls it (a stale schedule, a queued event).
  def live?
    enabled && workflow.present? && !workflow.deleted?
  end

  # Does the event data satisfy every condition in the predicate? Supports
  # equality (scalar values), operator objects ({"op","value"}) and dot-path
  # fields. Empty predicate ⇒ matches any event of this type. See TriggerFilter.
  # A chat message's text compares without regard to case: people type
  # "Deploy" and "deploy" for the same command. A chat trigger's channel is
  # matched by .listening_in, before this. Every field of an email compares
  # without regard to case, and its subject without Re: or Fwd:.
  def matches?(data)
    return matches_action?(data) && clicker_allowed?(data) if chat_action?
    return false unless tracker_scope_matches?(data) && repository_scope_matches?(data) && aixle_change_allowed?(data)

    conditions = chat? ? filter_predicate.to_h.except("channel") : filter_predicate
    return TriggerFilter.match?(conditions, EmailTriggers::TriggerSupport.filter_data(data), ignore_case: conditions.to_h.keys) if email?

    TriggerFilter.match?(conditions, data, ignore_case: chat? ? %w[text] : [])
  end

  # A button trigger's conditions (the button, its value), whoever clicked.
  def matches_action?(data)
    chat_action? && TriggerFilter.match?(filter_predicate.to_h.except("channel", *clicker_conditions.keys), data)
  end

  # The person behind a click, by the Aixle account their messenger account is
  # linked to — never by name or email.
  def clicker_allowed?(data)
    return false unless names_clicker?(data)
    return true if clickable_by.anyone?

    id = data.to_h["aixle_user_id"]
    user = id.present? ? User.authenticatable.find_by(id: id) : nil
    project.present? && project.accessible_by?(user)
  end

  # Do the trigger's own conditions on who clicked let this person in?
  def names_clicker?(data)
    TriggerFilter.match?(clicker_conditions, data)
  end

  # Could this person click once they link an Aixle account? Not when they have
  # one, or when the trigger asks for another messenger account.
  def link_may_admit?(data)
    data.to_h["aixle_user_id"].nil? && TriggerFilter.match?(clicker_conditions.except("aixle_user_id"), data)
  end

  def webhook?
    event_type.to_s.start_with?(WEBHOOK_EVENT_PREFIX)
  end

  def tracker_event?
    event_type.to_s.start_with?(TRACKER_EVENT_PREFIX)
  end

  def email?
    event_type == EMAIL_EVENT_TYPE
  end

  def pull_request_event?
    event_type.to_s.start_with?(PULL_REQUEST_EVENT_PREFIX)
  end

  private

  def clicker_conditions
    filter_predicate.to_h.select { |key, _| CLICKER_FIELDS.include?(key.to_s.split(".").first) }
  end

  def run_as_can_own_runs
    problem = WorkflowTriggers::RunAs.ineligibility(project, created_by)
    errors.add(:base, "Run as #{problem}") if problem
  end

  def run_as_team_in_project
    errors.add(:run_as_team, "must be a team of this project") unless run_as_team&.project_id == project_id
  end

  def chat_conditions_name_no_place
    routing = filter_predicate.to_h.keys.map(&:to_s).select { |key| self.class.chat_routing_key?(key) }
    # The stored copy of the trigger's own channel, sent back unchanged.
    routing -= [ "channel" ] if chat_conversation && filter_predicate.to_h["channel"].to_s == chat_conversation.external_id
    return if routing.empty?

    errors.add(:filter_predicate, "can't name where a message comes from (#{routing.join(', ')}) — choose the trigger's channel instead")
  end

  def chat_channel_usable
    problem = chat_channel_problem
    errors.add(:chat_channel, problem) if problem
  end

  def chat_channel_problem
    return "is required — connect a channel to this company and choose it" if chat_conversation.nil?
    return "belongs to another messenger" if chat_conversation.provider.to_s != chat_provider.to_s
    return "can't be a direct chat" if chat_conversation.direct?

    connected = project && ChatChannelConnection.serving_project(project).exists?(chat_conversation_id: chat_conversation_id)
    return "is not connected to this project" unless connected

    reachable = project && ChatConversation.in_workspace_of(Integration.visible_for_project(project).select(:id))
                                           .exists?(id: chat_conversation_id)
    reachable ? nil : "is in a workspace connected for another project"
  end

  # Kept beside the channel until every running release matches on the
  # channel itself, not on this condition.
  def mirror_chat_channel
    filter = filter_predicate.to_h.except("channel")
    filter["channel"] = chat_conversation.external_id if chat_conversation
    self.filter_predicate = filter unless filter == filter_predicate.to_h
  end

  def disable_webhook_endpoint
    return if TriggerBinding.where(project_id: project_id, event_type: event_type).exists?

    WebhookEndpoint.where(project_id: project_id).where("config ->> 'event_type' = ?", event_type)
                   .update_all(enabled: false, updated_at: Time.current)
  end

  def email_inbox_in_project
    errors.add(:email_inbox, "is required") if email_inbox.nil?
    errors.add(:email_inbox, "must be an address of this project") if email_inbox && email_inbox.project_id != project_id
  end

  def destroy_unused_email_inbox
    inbox = EmailInbox.find_by(id: email_inbox_id)
    inbox.destroy if inbox && !inbox.trigger_bindings.exists?
  end

  def normalize_chat_trigger
    keep_chat_provider if persisted? && chat?
  end

  def chat_provider_changed?
    return false if new_record?

    filter_predicate_was.to_h["provider"].to_s != chat_provider.to_s
  end

  def chat_connected?
    chat_provider.present? && project.present? &&
      Integration.active.visible_for_project(project).exists?(provider: chat_provider)
  end

  def tracker_scope_matches?(data)
    return true unless tracker_event? && project_tracker_id

    data.to_h.dig("tracker", "id").to_i == project_tracker_id
  end

  def repository_scope_matches?(data)
    return true unless pull_request_event? && repository_id

    data.to_h.dig("repository", "id").to_i == repository_id
  end

  def aixle_change_allowed?(data)
    origin = data.to_h["origin"]
    return true unless (tracker_event? || pull_request_event?) && origin.is_a?(Hash) && origin["aixle"]

    case aixle_changes.to_s
    when "always" then true
    when "other_workflows" then Array(origin["chain"]).map(&:to_i).exclude?(workflow_id)
    else false
    end
  end

  # A binding keeps the tracker it names through a detach, so it stays editable
  # without being widened to any tracker; it just cannot be moved onto one.
  def project_tracker_in_project
    return if project_tracker && project_tracker.project_id == project_id &&
              (!project_tracker.detached? || !will_save_change_to_project_tracker_id?)

    errors.add(:project_tracker, "must be an attached tracker of this project")
  end

  # Every binding a tracker event matches starts its own run, so a copy would
  # start the workflow twice per event.
  def tracker_binding_not_duplicated
    copies = TriggerBinding.where(project_id: project_id, workflow_id: workflow_id, event_type: event_type,
                                  project_tracker_id: project_tracker_id)
                           .where("filter_predicate = ?::jsonb", filter_predicate.to_json)
    copies = copies.where.not(id: id) if persisted?
    return unless copies.exists?

    errors.add(:workflow, "already has a trigger for this tracker event with the same conditions")
  end

  # Only a repository of this project on a code host delivers pull-request events.
  def repository_in_project
    provider = repository&.integration&.provider.to_s
    return if repository && repository.scope_type == "Project" && repository.scope_id == project_id &&
              Repository::CODE_HOST_PROVIDERS.include?(provider)

    errors.add(:repository, "must be a repository of this project connected through GitHub, GitLab, Bitbucket or Azure DevOps")
  end

  def ensure_pull_request_event_delivery
    PullRequests::EnsureEventDeliveryJob.perform_later(id)
  end

  def ensure_tracker_event_delivery
    trackers = project_tracker ? [ project_tracker ] : ProjectTracker.usable.for_project(project)
    trackers.each { |tracker| Trackers::EnsureEventDeliveryJob.perform_later(tracker.id) }
  end

  def workflow_accessible_from_project
    return unless workflow && project
    return errors.add(:workflow, "is a draft: triggers start the live workflow") if workflow.draft?

    unless Workflow.visible_for_project(project).exists?(id: workflow_id)
      errors.add(:workflow, "must be accessible from this project")
    end
  end

  def create_task_requires_column
    return unless subject_policy_create_task? || subject_policy_find_or_create_task?

    errors.add(:subject_column, "is required when subject_policy is #{subject_policy}") if subject_column_id.blank?
  end

  def tracker_event_type_known
    return if Trackers::EventPipeline::EVENT_TYPES.include?(event_type)

    errors.add(:event_type, "must be one of #{Trackers::EventPipeline::EVENT_TYPES.join(', ')}")
  end

  def pull_request_event_type_known
    return if PullRequests::EventPipeline::EVENT_TYPES.include?(event_type)

    errors.add(:event_type, "must be one of #{PullRequests::EventPipeline::EVENT_TYPES.join(', ')}")
  end

  def normalize_schedule_config
    config = schedule_config.to_h.stringify_keys
    config["skip_while_running"] = ActiveModel::Type::Boolean.new.cast(config["skip_while_running"]) || false if config.key?("skip_while_running")
    self.schedule_config = config
  end

  def schedule_requires_cron
    return unless schedule?

    errors.add(:schedule_config, "must include a cron expression") if schedule_config["cron"].blank?
  end

  # Help is answered before any binding runs, so a trigger whose text command
  # is that word would appear in the catalog and never fire. Compare the
  # command itself (optional leading slash), not whether a looser operator
  # could also match the word.
  def chat_command_not_reserved
    return unless chat?
    return unless filter_predicate.is_a?(Hash)

    value = chat_text_command.to_s.strip
    return if value.blank?

    if value.match?(Chat::RESERVED_COMMAND)
      errors.add(:filter_predicate, "can't use #{value.delete_prefix('/').downcase} — Aixle answers that word before any trigger")
    elsif chat_provider == Chat::TeamsProvider::KEY && value.match?(Teams::Commands::RESERVED)
      errors.add(:filter_predicate, "can't use #{value.delete_prefix('/').downcase} — Teams answers it as a command")
    end
  end

  # Replacing a chat trigger's conditions keeps the messenger it listens to;
  # moving it to another one is assign_chat_provider.
  def keep_chat_provider
    previous = filter_predicate_was.to_h["provider"]
    return if previous.blank? || filter_predicate.to_h.key?("provider")

    self.filter_predicate = filter_predicate.to_h.merge("provider" => previous)
  end

  # A chat trigger matches whichever messenger it names, so it must name one.
  def chat_provider_named
    provider = filter_predicate.to_h["provider"]
    return if provider.is_a?(String) && Chat::PROVIDERS.key?(provider)

    errors.add(:filter_predicate, "must name the messenger: provider is one of #{Chat::PROVIDERS.keys.join(', ')}")
  end

  # Clicks reach Aixle from Slack only, and a trigger with no button named would
  # start on every click on any of the project's messages in its channel.
  def chat_action_named
    if chat_provider.present? && chat_provider != Chat::SlackProvider::KEY
      errors.add(:filter_predicate, "can't listen for button clicks in #{Chat.provider(chat_provider)&.label || chat_provider} yet — only in Slack")
    end
    condition = filter_predicate.to_h["action.id"]
    value = condition.is_a?(Hash) ? condition["value"] : condition
    errors.add(:filter_predicate, "must name the button: set action.id to the button's action_id") if value.to_s.strip.empty?
  end

  def chat_text_command
    text = filter_predicate["text"]
    return nil if text.blank?

    text.is_a?(Hash) ? text["value"] : text
  end

  # Off-board triggers (slack / webhook / schedule) fire unattended in
  # non-interactive mode, so every step must allow auto-run — otherwise the launch
  # is silently skipped at fire time (WorkflowService#validate_mode!). Column
  # triggers live in ColumnWorkflowBinding, which holds its auto mode to the same rule.
  def workflow_supports_auto_run
    return unless enabled? && workflow

    manual_steps = workflow.steps.not_deleted.reject(&:allow_non_interactive)
    return if manual_steps.empty?

    errors.add(:workflow,
      "can't run unattended — enable auto-run on these steps first: #{manual_steps.map(&:name).join(', ')}")
  end

  def reconcile_schedule?
    schedule? && TemporalService.enabled?
  end

  # The schedule fires as whoever the binding names at fire time, so a new Run as
  # alone leaves the Temporal schedule as it is.
  def schedule_needs_reconcile?
    reconcile_schedule? && !(previously_new_record? && !enabled?) && !only_run_as_changed?
  end

  def only_run_as_changed?
    run_as_keys = %w[created_by_id run_as_team_id]
    !previously_new_record? && (saved_changes.keys & run_as_keys).any? && (saved_changes.keys - run_as_keys - %w[updated_at]).empty?
  end

  def reconcile_schedule
    ScheduleReconciler.reconcile(self)
  end

  def remove_schedule
    ScheduleReconciler.remove(id)
  end
end
