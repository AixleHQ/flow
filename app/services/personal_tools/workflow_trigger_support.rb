# frozen_string_literal: true

module PersonalTools
  # Shared lookup for the workflow-trigger tools, mirroring
  # Api::V1::Projects::Workflows::TriggersController — one surface over two
  # record kinds:
  #   column                                      → ColumnWorkflowBinding (card enters a board column)
  #   chat / schedule / webhook / event / tracker / pull_request / email → TriggerBinding
  # Both describe a trigger through WorkflowTriggers::Serializer.
  module WorkflowTriggerSupport
    KINDS = WorkflowTriggers::Creator::KINDS
    CHAT_PROVIDERS = Chat::PROVIDERS.keys.freeze
    STATUS_REPORTING = %w[none failures lifecycle].freeze
    TRIGGER_MODES = %w[auto manual].freeze
    SUBJECT_POLICIES = %w[none existing_task create_task find_or_create_task].freeze
    AIXLE_CHANGES = %w[ignore other_workflows always].freeze
    CLICKABLE_BY = %w[project_members anyone].freeze
    VERIFICATION_STRATEGIES = %w[none slack_v0 hmac_sha256 shared_token].freeze

    # Mutable fields, mirroring the controller's permit lists.
    BINDING_FIELDS = %i[name trigger_mode enabled cooldown_seconds status_reporting
                        subject_policy subject_column_id subject_title_template
                        project_tracker_id repository_id aixle_changes copy_attachments chat_channel_id
                        clickable_by lock_buttons].freeze
    COLUMN_FIELDS = %i[trigger_mode cooldown_seconds].freeze
    SCHEDULE_KEYS = %w[cron timezone].freeze

    # What WorkflowTriggers::Serializer returns for either kind, as a `returns` spec (Tools::OutputSchemas).
    # One shape covers both, so the keys only one kind carries are optional.
    OUTPUT = begin
      schemas = Tools::OutputSchemas
      named = { id: :integer, name: :string }
      shared = {
        id: :integer, kind: schemas::Enum.new(KINDS), source: schemas::Enum.new(KINDS - %w[column] + %w[board]),
        event_type: :string, trigger_mode: schemas::Enum.new(TRIGGER_MODES), cooldown_seconds: :integer,
        created_by: schemas::Nullable.new(named), enabled: :boolean, workflow_id: :integer?, workflow_name: :string?
      }
      column = { board_column_id: :integer, column_name: :string }
      event = {
        chat_provider: :string?,
        chat_channel: schemas::Nullable.new({ id: :integer, name: :string?, label: :string, kind: :string,
                                              team_name: :string?, workspace: :string?, provider: :string }),
        name: :string?, filter_predicate: :object, subject_policy: schemas::Enum.new(SUBJECT_POLICIES),
        subject_column_id: :integer?, subject_title_template: :string?, schedule_config: :object,
        status_reporting: schemas::Enum.new(STATUS_REPORTING), clickable_by: schemas::Enum.new(CLICKABLE_BY),
        lock_buttons: :boolean, project_tracker_id: :integer?, repository_id: :integer?,
        aixle_changes: schemas::Enum.new(AIXLE_CHANGES), copy_attachments: :boolean,
        verification_strategy: schemas::Nullable.new(schemas::Enum.new(VERIFICATION_STRATEGIES)),
        webhook_url: :string?,
        email_inbox: schemas::Nullable.new({ id: :integer, address: :string,
                                             sender_policy: schemas::Enum.new(EmailInbox.sender_policy.values),
                                             allowed_senders: [ :string ], sender_name: :string?,
                                             replies_paused: :boolean }),
        run_as_team: schemas::Nullable.new(named)
      }
      shared.merge(column.merge(event).transform_values { |spec| schemas::Optional.new(spec) }).freeze
    end

    private

    # Column bindings reached only through this project's board — never a
    # global ColumnWorkflowBinding lookup by id.
    def column_bindings(project, workflow)
      ColumnWorkflowBinding
        .joins(board_column: :board)
        .where(boards: { project_id: project.id }, workflow_id: workflow.id)
    end

    def find_column_trigger!(project, workflow, id)
      trigger = column_bindings(project, workflow).find_by(id: id)
      raise Base::NotFoundError, "Column trigger #{id} not found on workflow #{workflow.id}" unless trigger

      trigger
    end

    def find_event_trigger!(workflow, id)
      trigger = workflow.trigger_bindings.find_by(id: id)
      raise Base::NotFoundError, "Trigger #{id} not found on workflow #{workflow.id}" unless trigger

      trigger
    end

    # Only the keys the caller actually sent: an update must not blank a field
    # that was simply omitted.
    def trigger_binding_attrs
      attrs = BINDING_FIELDS.each_with_object({}) { |key, acc| acc[key] = params[key] if params.key?(key) }
      attrs[:filter_predicate] = object_param(:filter_predicate) if params.key?(:filter_predicate)
      attrs[:schedule_config] = object_param(:schedule_config).slice(*SCHEDULE_KEYS) if params.key?(:schedule_config)
      attrs
    end

    def column_binding_attrs
      COLUMN_FIELDS.each_with_object({}) { |key, acc| acc[key] = params[key] if params.key?(key) }
    end

    def object_param(key)
      value = params[key]
      value.is_a?(Hash) ? value.to_h : {}
    end

    def serialize_column(trigger)
      WorkflowTriggers::Serializer.new.column(trigger)
    end

    def serialize_binding(trigger, endpoint: nil)
      endpoints = endpoint ? { trigger.event_type => endpoint } : WorkflowTriggers::Serializer.endpoints_for([ trigger ])
      WorkflowTriggers::Serializer.new(webhook_endpoints: endpoints).binding(trigger)
    end

    def serialize_bindings(triggers)
      serializer = WorkflowTriggers::Serializer.new(webhook_endpoints: WorkflowTriggers::Serializer.endpoints_for(triggers))
      triggers.map { |trigger| serializer.binding(trigger) }
    end
  end
end
