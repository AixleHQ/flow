# frozen_string_literal: true

module PersonalTools
  class CreateWorkflowTrigger < Base
    include WorkflowTriggerSupport

    tool do
      display_name "Create Workflow Trigger"
      description "Connect a trigger to a workflow so it launches on its own: a card entering a " \
                  "board column (kind=column), a message that mentions the bot in Slack or Microsoft Teams " \
                  "(chat, with chat_provider), a click on a Slack button an agent of this project posted " \
                  "(chat with event_type chat.action and filter_predicate {\"action.id\": \"<the button's action_id>\"}), " \
                  "a cron schedule (schedule), " \
                  "an inbound webhook (webhook), an event in a task tracker connected to the project " \
                  "(tracker: event_type tracker.issue.created, tracker.issue.status_changed, " \
                  "tracker.issue.assigned or tracker.comment.created; project_tracker_id picks one tracker, " \
                  "none means any), a review or comment on a pull request of a connected repository " \
                  "(pull_request: event_type pull_request.review.submitted or pull_request.comment.created; " \
                  "repository_id picks one repository, none means any), an email to an address the trigger gets " \
                  "(email, with optional `email` settings), or a custom platform event (event). " \
                  "IMPORTANT: the off-board kinds (chat, schedule, webhook, event, tracker, pull_request, email) fire " \
                  "unattended, so EVERY step of the workflow must have auto-run (allow_non_interactive) enabled — " \
                  "otherwise this call is rejected and the error names the steps still waiting on a " \
                  "human. A column trigger in auto mode fires unattended too and has the same rule; " \
                  "one in manual mode puts a person on the button and does not. " \
                  "kind=webhook also provisions an inbound endpoint and returns webhook_url and " \
                  "webhook_secret; the secret is shown only in this response. kind=email returns the trigger's " \
                  "address in email_inbox.address."
      audience :user
      tags :workflows
      param :project_id, type: :integer, description: "Project id.", required: true
      param :workflow_id, type: :integer, description: "Workflow id.", required: true
      param :kind, type: :string, enum: WorkflowTriggerSupport::KINDS, required: true,
                   description: "What launches the workflow."
      param :board_column_id, type: :integer,
                              description: "Board column whose incoming cards fire the workflow. Required for kind=column."
      param :event_type, type: :string,
                         description: "Event name for kind=event — an inbound webhook's own 'webhook.<token>' " \
                                      "(list_workflow_triggers shows it); chat messages are kind=chat. " \
                                      "For kind=chat, chat.message (default: a message mentioning the bot) or " \
                                      "chat.action (a click on a button an agent posted; Slack only). " \
                                      "For kind=tracker, one of the tracker.* types; for kind=pull_request, " \
                                      "pull_request.review.submitted or pull_request.comment.created. Other " \
                                      "GitHub events start a workflow through kind=webhook. Ignored for the other kinds, " \
                                      "which set their own event type."
      param :name, type: :string, description: "Human-readable label for this trigger."
      param :trigger_mode, type: :string, enum: WorkflowTriggerSupport::TRIGGER_MODES,
                           description: "auto starts the run immediately; manual only offers it. Defaults to auto."
      param :enabled, type: :boolean, description: "Whether the trigger fires. Defaults to true; column triggers are always on."
      param :cooldown_seconds, type: :integer, description: "Minimum gap between two firings. Defaults to 5 for column triggers, 0 otherwise."
      param :status_reporting, type: :string, enum: WorkflowTriggerSupport::STATUS_REPORTING,
                               description: "What a run tells the place it came from. none; failures (one message or tracker " \
                                            "comment when it fails); lifecycle (chat only: one status card in the thread, " \
                                            "edited as the run starts and ends). Chat triggers default to lifecycle."
      param :subject_policy, type: :string, enum: WorkflowTriggerSupport::SUBJECT_POLICIES,
                             description: "Which board task the run is about: none, existing_task, create_task, or " \
                                          "find_or_create_task (tracker and pull_request triggers: reuse the task " \
                                          "linked to the issue or pull request, else create one). The last two need " \
                                          "subject_column_id."
      param :subject_column_id, type: :integer, description: "Board column the new card lands in when subject_policy is create_task."
      param :subject_title_template, type: :string, description: "Title template for the card created by subject_policy=create_task."
      param :project_tracker_id, type: :integer,
                                 description: "kind=tracker: the project tracker to listen to. Omit for any tracker in the project."
      param :repository_id, type: :integer,
                            description: "kind=pull_request: the repository to listen to (from list_repositories). " \
                                         "Omit for any repository of the project on GitHub, GitLab, Bitbucket or " \
                                         "Azure DevOps."
      param :aixle_changes, type: :string, enum: WorkflowTriggerSupport::AIXLE_CHANGES,
                            description: "kind=tracker or pull_request: what to do with changes, reviews and comments " \
                                         "Aixle itself made. ignore (default), " \
                                         "other_workflows (chain workflows, never re-enter one), or always."
      param :copy_attachments, type: :boolean,
                               description: "kind=tracker: copy the issue's files onto the run's task when a run " \
                                            "starts, so people see them on the card and every step finds them in " \
                                            "/workspace/tracker/. Off by default."
      param :chat_provider, type: :string, enum: WorkflowTriggerSupport::CHAT_PROVIDERS,
                            description: "kind=chat: the messenger to listen to. Required for kind=chat."
      param :chat_channel_id, type: :integer,
                              description: "kind=chat: the one channel the trigger listens to, from list_chat_channels. " \
                                           "Required to enable a chat trigger. A channel not listed there is connected " \
                                           "with create_chat_connect_code; create the trigger with enabled=false until then."
      param :filter_predicate, type: :object,
                               description: "Only fire when the event data contains these key/value pairs, " \
                                            "e.g. {\"text\": {\"op\": \"starts_with\", \"value\": \"deploy\"}}. A chat " \
                                            "message's text has the bot's mention removed. A chat trigger's channel is " \
                                            "chat_channel_id, never a condition. A button trigger (chat.action) needs " \
                                            "\"action.id\" and may add \"action.value\". Empty means every event of this type."
      param :schedule_config, type: :object,
                              description: "Required for kind=schedule: {\"cron\": \"0 9 * * 1-5\", \"timezone\": " \
                                           "\"Europe/Berlin\"}. ALWAYS pass timezone explicitly — an empty timezone " \
                                           "makes Temporal schedule in UTC, which drifts by an hour under DST."
      param :verification_strategy, type: :string, enum: WorkflowTriggerSupport::VERIFICATION_STRATEGIES,
                                    description: "How the inbound webhook is authenticated (kind=webhook). Defaults to " \
                                                 "shared_token; none lets anyone who has the URL run the workflow."
      param :secret, type: :string, description: "Shared secret for the webhook's verification strategy (kind=webhook). " \
                                                 "Generated when omitted."
      param :clickable_by, type: :string, enum: WorkflowTriggerSupport::CLICKABLE_BY,
                           description: "chat.action: who may start a run with a click. project_members (default) is " \
                                        "people whose linked Aixle account can open the project; anyone is everyone " \
                                        "in the channel."
      param :lock_buttons, type: :boolean,
                           description: "chat.action: after the first click that starts a run, replace that button " \
                                        "block with who chose what, so the decision is taken once. Defaults to true."
      param :email, type: :object,
                    description: "kind=email: {\"address_prefix\": \"deck-review\" (lowercase letters, digits, dashes; a random " \
                                 "part is added), \"sender_policy\": \"anyone\" | \"members\" | \"list\", \"allowed_senders\": " \
                                 "[\"alice@example.com\", \"@example.com\"], \"sender_name\": \"name replies are sent as\"}. " \
                                 "Only senders whose mail passes DMARC count for members and list."
      param :run_as_team_id, type: :integer,
                             description: "Off-board kinds: the project team (from list_project_teams) whose members run the " \
                                          "trigger, one picked per run by the team's strategy. Company admins and " \
                                          "the project owner only."
    end

    def execute
      kind = params[:kind].to_s
      return error("Unsupported trigger kind: #{kind}") unless WorkflowTriggerSupport::KINDS.include?(kind)

      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      workflow = find_workflow!(project)
      if params[:run_as_team_id].present?
        return error("A column trigger runs as the person the card is on — it has no Run as") if kind == "column"

        authorize!(project, :change_run_as?, policy: Api::V1::Projects::Workflows::TriggersPolicy, project: project)
      end

      result = WorkflowTriggers::Creator.call(
        project: project, workflow: workflow, user: user, kind: kind, attributes: creator_attributes(kind)
      )
      success(serialize_result(result))
    rescue WorkflowTriggers::Creator::BoardMissingError
      error("This project has no board — create one with setup_board before adding a column trigger.")
    rescue WorkflowTriggers::Creator::UnsupportedKindError => e
      error(e.message)
    rescue ActiveRecord::RecordNotFound
      error("Board column #{params[:board_column_id]} not found on this project's board")
    rescue ActiveRecord::RecordInvalid => e
      error(e.record.errors.full_messages.join(", "))
    rescue Temporalio::Error => e
      # Schedule triggers reconcile onto Temporal synchronously on save: the
      # binding IS persisted and only the scheduling failed. Re-saving retries,
      # and the worker-boot sync re-reconciles.
      Rails.logger.error("[personal-mcp] Temporal scheduling failed: #{e.message}")
      error("Trigger saved, but scheduling it failed — re-save to retry. (#{e.message})")
    end

    private

    def creator_attributes(kind)
      return params.to_h.symbolize_keys.slice(:board_column_id, :trigger_mode, :cooldown_seconds) if kind == "column"

      trigger_binding_attrs.merge(
        event_type: params[:event_type],
        chat_provider: params[:chat_provider],
        verification_strategy: params[:verification_strategy],
        secret: params[:secret],
        run_as_team_id: params[:run_as_team_id],
        email: object_param(:email)
      )
    end

    def serialize_result(result)
      return serialize_column(result.trigger) if result.kind == "column"

      endpoint = result.webhook_endpoint
      payload = serialize_binding(result.trigger, endpoint: endpoint)
      endpoint ? payload.merge(webhook_secret: endpoint.secret) : payload
    end
  end
end
