# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    module Projects
      module Workflows
        class TriggersControllerTest < ActionController::TestCase
          setup do
            @company = create(:company)
            @user = create(:user, :onboarding_completed, company: @company)
            @project = create(:project, company: @company, owner: @user)
            @board = create(:board, project: @project)
            @column = create(:board_column, board: @board)
            @workflow = create(:workflow, scope: @project)
            sign_in @user
          end

          def json
            JSON.parse(response.body)
          end

          # An active Slack install with one channel connected to the company.
          def connect_slack!
            install = create(:integration, provider: :slack, status: :active, company: @company, project: nil)
            @channel = connect_chat_channel(company: @company, integration: install)
            install
          end

          test "index lists column and event triggers for the workflow" do
            ColumnWorkflowBinding.create!(board_column: @column, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0)
            create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: "chat.message")

            get :index, params: { project_id: @project.id, workflow_id: @workflow.id }

            assert_response :success
            kinds = json["triggers"].map { |t| t["kind"] }.sort
            assert_equal %w[chat column], kinds
          end

          test "index lists an archived workflow's triggers, and the workflow takes no new ones" do
            create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: "chat.message")
            Versions.archive!(@workflow, actor: Versions::Actor.ui(@user))

            get :index, params: { project_id: @project.id, workflow_id: @workflow.id }

            assert_response :success
            assert_equal [ [ "chat", false ] ], json["triggers"].map { |t| t.values_at("kind", "enabled") }

            assert_no_difference "TriggerBinding.count" do
              post :create, params: { project_id: @project.id, workflow_id: @workflow.id,
                                      trigger: { kind: "chat", event_type: "chat.message" } }, as: :json
            end
            assert_response :not_found
          end

          test "create tracker trigger stores its tracker, how it treats Aixle's own changes, and whether it copies files" do
            integration = create(:integration, :azure_devops, :active, company: @company, project: @project)
            tracker = create(:project_tracker, integration: integration)

            post :create, params: { project_id: @project.id, workflow_id: @workflow.id, trigger: {
              kind: "tracker", event_type: "tracker.issue.status_changed", project_tracker_id: tracker.id,
              aixle_changes: "other_workflows", subject_policy: "find_or_create_task", subject_column_id: @column.id,
              copy_attachments: true, filter_predicate: { "change.to.name" => { op: "in", value: [ "Ready for AI" ] } }
            } }, as: :json

            assert_response :created
            assert_equal [ "tracker", tracker.id, "other_workflows", true ],
                         [ json["kind"], json["project_tracker_id"], json["aixle_changes"], json["copy_attachments"] ]
            assert TriggerBinding.sole.copy_attachments
            assert_equal({ "op" => "in", "value" => [ "Ready for AI" ] },
                         TriggerBinding.sole.filter_predicate["change.to.name"])
          end

          test "creating a Slack trigger persists a chat TriggerBinding for Slack" do
            connect_slack!
            assert_difference -> { TriggerBinding.count }, 1 do
              post :create, params: {
                project_id: @project.id, workflow_id: @workflow.id,
                trigger: { kind: "chat", chat_provider: "slack", chat_channel_id: @channel.id, subject_policy: "create_task",
                           subject_column_id: @column.id }
              }
            end
            assert_response :created
            assert_equal [ "chat.message", "chat", "slack" ], json.values_at("event_type", "kind", "chat_provider")
            assert_equal [ @channel.id, "#{ChatChannelTestHelper::SLACK_CHANNEL}" ], json["chat_channel"].values_at("id", "label")
            assert_equal({ "provider" => "slack" }, json["filter_predicate"])
            assert_equal @channel, TriggerBinding.sole.chat_conversation
          end

          test "a Slack trigger follows its runs with a status card unless it is silenced" do
            connect_slack!
            post :create, params: {
              project_id: @project.id, workflow_id: @workflow.id,
              trigger: { kind: "chat", chat_provider: "slack", chat_channel_id: @channel&.id, subject_policy: "none" }
            }

            assert_response :created
            assert_equal "lifecycle", json["status_reporting"]
            binding = TriggerBinding.find(json["id"])

            patch :update, params: {
              project_id: @project.id, workflow_id: @workflow.id, id: binding.id,
              trigger: { status_reporting: "none" }
            }

            assert_response :success
            assert_equal "none", json["status_reporting"]
            assert_equal "none", binding.reload.status_reporting
          end

          test "a Teams chat trigger says how it reports back, and keeps its messenger when its conditions change" do
            teams = create(:integration, provider: :teams, status: :active, company: @company, project: nil)
            channel = connect_chat_channel(company: @company, provider: "teams", integration: teams)
            post :create, params: {
              project_id: @project.id, workflow_id: @workflow.id,
              trigger: { kind: "chat", chat_provider: "teams", chat_channel_id: channel.id,
                         status_reporting: "failures", subject_policy: "none" }
            }, as: :json
            assert_response :created
            assert_equal [ "chat", "teams", "failures" ], json.values_at("kind", "chat_provider", "status_reporting")

            patch :update, params: {
              project_id: @project.id, workflow_id: @workflow.id, id: json["id"],
              trigger: { filter_predicate: { "text" => "deploy" }, status_reporting: "lifecycle" }
            }, as: :json

            assert_response :success
            assert_equal({ "text" => "deploy", "provider" => "teams" }, json["filter_predicate"])
            assert_equal "lifecycle", json["status_reporting"]
          end

          test "a chat trigger's channel is chosen among the project's, never named in its conditions" do
            connect_slack!
            foreign = connect_chat_channel(company: create(:company), external_id: "C0FOREIGN1")

            post :create, params: { project_id: @project.id, workflow_id: @workflow.id, trigger: {
              kind: "chat", chat_provider: "slack", filter_predicate: { channel: "C0FOREIGN1" }, subject_policy: "none"
            } }, as: :json
            assert_response :unprocessable_entity
            assert_includes json["message"], "can't name where a message comes from (channel)"

            post :create, params: { project_id: @project.id, workflow_id: @workflow.id, trigger: {
              kind: "chat", chat_provider: "slack", chat_channel_id: foreign.id, subject_policy: "none"
            } }, as: :json
            assert_response :unprocessable_entity
            assert_includes json["message"], "Chat channel is not connected to this project"
            assert_equal 0, TriggerBinding.count
          end

          test "a Slack trigger is refused, on create and when switched on, until the company connects Slack" do
            assert_no_difference -> { TriggerBinding.count } do
              post :create, params: {
                project_id: @project.id, workflow_id: @workflow.id,
                trigger: { kind: "chat", chat_provider: "slack", chat_channel_id: @channel&.id, subject_policy: "none" }
              }
            end
            assert_response :unprocessable_entity
            assert_includes json["message"], TriggerBinding.chat_not_connected("Slack")

            binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                               event_type: "chat.message", enabled: false)
            patch :update, params: {
              project_id: @project.id, workflow_id: @workflow.id, id: binding.id, trigger: { enabled: true }
            }
            assert_response :unprocessable_entity
            assert_not binding.reload.enabled
          end

          test "create webhook trigger provisions an endpoint and returns its url + secret" do
            assert_difference -> { TriggerBinding.count } => 1, -> { WebhookEndpoint.count } => 1 do
              post :create, params: {
                project_id: @project.id, workflow_id: @workflow.id,
                trigger: { kind: "webhook", verification_strategy: "hmac_sha256", secret: "shh",
                           filter_predicate: { ref: "refs/heads/main" }, subject_policy: "none" }
              }
            end
            assert_response :created
            assert_match %r{/webhooks/in/wh-}, json["webhook_url"]
            assert_equal "shh", json["webhook_secret"]
            assert_match(/\Awebhook\./, json["event_type"])

            get :index, params: { project_id: @project.id, workflow_id: @workflow.id }
            listed = json["triggers"].sole
            assert_equal [ "hmac_sha256", @workflow.id ], listed.values_at("verification_strategy", "workflow_id")
            assert_match %r{/webhooks/in/wh-}, listed["webhook_url"]
            assert_not listed.key?("webhook_secret")
          end

          test "a webhook trigger created without a strategy demands a generated shared token" do
            post :create, params: {
              project_id: @project.id, workflow_id: @workflow.id,
              trigger: { kind: "webhook", subject_policy: "none" }
            }

            assert_response :created
            endpoint = WebhookEndpoint.find_by!(slug: json["webhook_url"].split("/").last)
            assert_equal "shared_token", endpoint.verification_strategy
            assert_equal endpoint.secret, json["webhook_secret"]
            assert_operator json["webhook_secret"].length, :>=, 32
          end

          test "create column trigger persists a ColumnWorkflowBinding" do
            assert_difference -> { ColumnWorkflowBinding.count }, 1 do
              post :create, params: {
                project_id: @project.id, workflow_id: @workflow.id,
                trigger: { kind: "column", board_column_id: @column.id, trigger_mode: "auto", cooldown_seconds: 7 }
              }
            end
            assert_response :created
            assert_equal "column", json["kind"]
            assert_equal 7, json["cooldown_seconds"]
          end

          test "create column trigger returns 422 when the project has no board" do
            boardless_project = create(:project, company: @company, owner: @user)
            boardless_workflow = create(:workflow, scope: boardless_project)

            assert_no_difference -> { ColumnWorkflowBinding.count } do
              post :create, params: {
                project_id: boardless_project.id, workflow_id: boardless_workflow.id,
                trigger: { kind: "column", board_column_id: 0, trigger_mode: "auto", cooldown_seconds: 5 }
              }
            end

            assert_response :unprocessable_entity
            assert_match(/no board/i, json["message"])
          end

          test "create schedule trigger persists schedule_config" do
            assert_difference -> { TriggerBinding.count }, 1 do
              post :create, params: {
                project_id: @project.id, workflow_id: @workflow.id,
                trigger: { kind: "schedule", schedule_config: { cron: "0 9 * * 1-5", timezone: "UTC" }, subject_policy: "none" }
              }
            end
            assert_response :created
            assert_equal "schedule", json["kind"]
            assert_equal "schedule.fired", json["event_type"]
            assert_equal "0 9 * * 1-5", json["schedule_config"]["cron"]
          end

          test "a schedule trigger keeps its choice to skip while its last run is still going" do
            post :create, params: {
              project_id: @project.id, workflow_id: @workflow.id,
              trigger: { kind: "schedule", schedule_config: { cron: "*/10 * * * *", timezone: "UTC", skip_while_running: "true" },
                         subject_policy: "none" }
            }

            assert_response :created
            assert_equal true, json["schedule_config"]["skip_while_running"] # rubocop:disable Minitest/AssertTruthy
          end

          test "unsupported kind is rejected" do
            post :create, params: { project_id: @project.id, workflow_id: @workflow.id, trigger: { kind: "nonsense" } }
            assert_response :unprocessable_entity
          end

          test "creating a trigger records the signed-in user as its creator" do
            connect_slack!
            post :create, params: {
              project_id: @project.id, workflow_id: @workflow.id,
              trigger: { kind: "column", board_column_id: @column.id, trigger_mode: "auto", cooldown_seconds: 5 }
            }
            assert_response :created
            assert_equal({ "id" => @user.id, "name" => @user.name }, json["created_by"])
            assert_equal @user.id, ColumnWorkflowBinding.find(json["id"]).created_by_id

            post :create, params: {
              project_id: @project.id, workflow_id: @workflow.id,
              trigger: { kind: "chat", chat_provider: "slack", chat_channel_id: @channel&.id, subject_policy: "none" }
            }
            assert_response :created
            assert_equal({ "id" => @user.id, "name" => @user.name }, json["created_by"])
            assert_equal @user.id, TriggerBinding.find(json["id"]).created_by_id
          end

          test "index names the creator of each trigger, and reports none for a trigger without one" do
            ColumnWorkflowBinding.create!(board_column: @column, workflow: @workflow, created_by: @user,
                                          trigger_mode: :auto, cooldown_seconds: 0)
            orphan = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                              event_type: "chat.message")
            orphan.update_column(:created_by_id, nil)

            get :index, params: { project_id: @project.id, workflow_id: @workflow.id }

            assert_response :success
            by_kind = json["triggers"].index_by { |t| t["kind"] }
            assert_equal({ "id" => @user.id, "name" => @user.name }, by_kind["column"]["created_by"])
            assert_nil by_kind["chat"]["created_by"]
          end

          test "editing a trigger leaves its creator alone" do
            creator = create(:user, :onboarding_completed, company: @company)
            binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: creator,
                                               event_type: "chat.message", name: "before")
            column_binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: @workflow,
                                                           created_by: creator, trigger_mode: :auto, cooldown_seconds: 0)

            patch :update, params: {
              project_id: @project.id, workflow_id: @workflow.id, id: binding.id,
              trigger: { name: "after", enabled: false }
            }
            assert_response :success
            assert_equal creator.id, binding.reload.created_by_id
            assert_equal({ "id" => creator.id, "name" => creator.name }, json["created_by"])

            patch :update, params: {
              project_id: @project.id, workflow_id: @workflow.id, id: column_binding.id, kind: "column",
              trigger: { trigger_mode: "manual", cooldown_seconds: 30 }
            }
            assert_response :success
            assert_equal creator.id, column_binding.reload.created_by_id
          end

          test "destroy removes an event trigger" do
            binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: "chat.message")
            assert_difference -> { TriggerBinding.count }, -1 do
              delete :destroy, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id }
            end
            assert_response :no_content
          end

          test "destroying a webhook trigger turns its endpoint off" do
            post :create, params: { project_id: @project.id, workflow_id: @workflow.id, trigger: { kind: "webhook", subject_policy: "none" } }
            binding = TriggerBinding.find(json["id"])
            endpoint = WebhookEndpoint.find_by!(slug: json["webhook_url"].split("/").last)

            delete :destroy, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id }

            assert_response :no_content
            assert_not endpoint.reload.enabled
          end

          test "destroy removes a column trigger" do
            binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0)
            assert_difference -> { ColumnWorkflowBinding.count }, -1 do
              delete :destroy, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id, kind: "column" }
            end
            assert_response :no_content
          end

          test "the owner points a trigger at another member, and the trigger keeps its id and settings" do
            member = create(:user, :onboarding_completed, company: @company)
            @project.add_collaborator(member)
            create(:agent_credential, user: member, company: @company)
            binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                               event_type: "webhook.deploy", cooldown_seconds: 30)

            patch :update, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id,
                                     trigger: { run_as_user_id: member.id } }, as: :json

            assert_response :success
            assert_equal [ binding.id, member.id ], [ json["id"], json.dig("created_by", "id") ]
            binding.reload
            assert_equal [ member, 30 ], [ binding.created_by, binding.cooldown_seconds ]
            assert_equal [ @user.id, member.id ], Audit.where(auditable: binding).sole.audited_changes["created_by_id"]
          end

          test "a column trigger has no Run as to change" do
            binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: @workflow, created_by: @user,
                                                    trigger_mode: :auto, cooldown_seconds: 0)

            patch :update, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id, kind: "column",
                                     trigger: { run_as_user_id: @user.id } }, as: :json

            assert_response :unprocessable_entity
            assert_match(/runs as the person the card is on/, json["message"])

            collaborator = create(:user, :onboarding_completed, company: @company)
            @project.add_collaborator(collaborator)
            sign_in collaborator
            patch :update, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id, kind: "column",
                                     trigger: { run_as_user_id: @user.id } }, as: :json

            assert_response :unprocessable_entity
          end

          test "index offers the members a trigger can run as only to whoever may change it" do
            get :index, params: { project_id: @project.id, workflow_id: @workflow.id }

            assert_equal true, json.dig("run_as", "editable") # rubocop:disable Minitest/AssertTruthy
            assert_equal [ @user.id ], json.dig("run_as", "members").map { |m| m["id"] }

            collaborator = create(:user, :onboarding_completed, company: @company)
            @project.add_collaborator(collaborator)
            sign_in collaborator
            get :index, params: { project_id: @project.id, workflow_id: @workflow.id }

            assert_equal({ "editable" => false, "members" => [], "teams" => [] }, json["run_as"])
          end

          test "a trigger runs as a team, which index offers and lists; naming a person later clears it" do
            team = create(:project_team, project: @project, name: "Planner")
            binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                               event_type: "webhook.deploy")

            patch :update, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id,
                                     trigger: { run_as_team_id: team.id } }, as: :json

            assert_response :success
            assert_equal({ "id" => team.id, "name" => "Planner" }, json["run_as_team"])
            assert_equal team, binding.reload.run_as_team

            get :index, params: { project_id: @project.id, workflow_id: @workflow.id }
            assert_equal [ { "id" => team.id, "name" => "Planner" } ], json.dig("run_as", "teams")
            assert_equal team.id, json["triggers"].find { |t| t["id"] == binding.id }.dig("run_as_team", "id")

            patch :update, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id,
                                     trigger: { run_as_user_id: @user.id } }, as: :json
            assert_nil binding.reload.run_as_team
          end

          test "creating a trigger that runs as a team takes the right to change Runs as" do
            create(:step, :non_interactive, workflow: @workflow)
            team = create(:project_team, project: @project)
            collaborator = create(:user, :onboarding_completed, company: @company)
            @project.add_collaborator(collaborator)
            sign_in collaborator

            post :create, params: { project_id: @project.id, workflow_id: @workflow.id,
                                    trigger: { kind: "event", event_type: "custom.nightly", run_as_team_id: team.id } },
                          as: :json

            assert_response :forbidden
            assert_equal 0, TriggerBinding.count

            sign_in @user
            post :create, params: { project_id: @project.id, workflow_id: @workflow.id,
                                    trigger: { kind: "event", event_type: "custom.nightly", run_as_team_id: team.id } },
                          as: :json
            assert_response :created
            assert_equal team, TriggerBinding.sole.run_as_team
          end

          test "a team from another project is refused" do
            other = create(:project_team, project: create(:project, company: @company, owner: @user))
            binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                               event_type: "webhook.deploy")

            patch :update, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id,
                                     trigger: { run_as_team_id: other.id } }, as: :json

            assert_response :unprocessable_entity
            assert_nil binding.reload.run_as_team
          end

          test "an email trigger gets its own address and the sender settings it was given" do
            post :create, params: { project_id: @project.id, workflow_id: @workflow.id, trigger: {
              kind: "email", name: "Deck intake", subject_column_id: @column.id,
              email: { sender_policy: "list", allowed_senders: [ "@example.com" ], sender_name: "Deals" }
            } }, as: :json

            assert_response :created
            assert_equal [ "email", "email", "find_or_create_task" ], json.values_at("kind", "source", "subject_policy")
            inbox = json["email_inbox"]
            assert_match(/\A[a-z2-7]{16}@in\.flow\.test\z/, inbox["address"])
            assert_equal [ "list", [ "@example.com" ], "Deals", false ],
                         inbox.values_at("sender_policy", "allowed_senders", "sender_name", "replies_paused")
            assert_equal @user, EmailInbox.sole.created_by
          end

          test "an email trigger can't be created where inbound email is not set up, and leaves no address" do
            Settings.stubs(:inbound_email).returns(Hashie::Mash.new(domain: ""))

            post :create, params: { project_id: @project.id, workflow_id: @workflow.id, trigger: { kind: "email" } }, as: :json

            assert_response :unprocessable_entity
            assert_match(/not set up/, json["message"])
            assert_equal 0, EmailInbox.count
          end

          test "an email trigger's senders change by edit, its address only by changing it" do
            inbox = create(:email_inbox, project: @project)
            binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                               event_type: "email.received", email_inbox: inbox)
            old = inbox.address

            patch :update, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id,
                                     trigger: { email: { sender_policy: "members", sender_name: "Deals" } } }, as: :json
            assert_response :success
            assert_equal [ "members", "Deals", old ], json["email_inbox"].values_at("sender_policy", "sender_name", "address")

            post :rotate_email_address, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id }, as: :json
            assert_response :success
            assert_not_equal old, json.dig("email_inbox", "address")
            assert_match(/\A[a-z2-7]{16}@/, json.dig("email_inbox", "address"))
          end

          test "an email trigger's address takes a name on create and on change, and keeps it when none is given" do
            post :create, params: { project_id: @project.id, workflow_id: @workflow.id,
                                    trigger: { kind: "email", email: { address_name: "deck-review" } } }, as: :json
            assert_response :created
            assert_match(/\Adeck-review-[a-z2-7]{10}@/, json.dig("email_inbox", "address"))
            assert_equal "deck-review", json.dig("email_inbox", "address_name")
            member = { project_id: @project.id, workflow_id: @workflow.id, id: json["id"] }

            post :rotate_email_address, params: member, as: :json
            assert_match(/\Adeck-review-[a-z2-7]{10}@/, json.dig("email_inbox", "address"))
            post :rotate_email_address, params: member.merge(address_name: "deals"), as: :json
            kept = json.dig("email_inbox", "address")
            assert_match(/\Adeals-[a-z2-7]{10}@/, kept)

            post :rotate_email_address, params: member.merge(address_name: "not a name"), as: :json
            assert_response :unprocessable_content
            assert_equal kept, EmailInbox.sole.address
          end

          test "paused replies resume, and recent emails list what reached the address newest first" do
            inbox = create(:email_inbox, project: @project, replies_paused_at: Time.current, replies_paused_reason: "bounces")
            binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                               event_type: "email.received", email_inbox: inbox)
            create(:email_message, email_inbox: inbox, subject: "First", created_at: 1.hour.ago)
            create(:email_message, email_inbox: inbox, subject: "Spam", status: "dropped", drop_reason: "spam")

            post :resume_email_replies, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id }, as: :json
            assert_response :success
            assert_equal false, json.dig("email_inbox", "replies_paused") # rubocop:disable Minitest/RefuteFalse

            get :emails, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id }, as: :json
            assert_response :success
            assert_equal [ [ "Spam", "dropped", "spam" ], [ "First", "accepted", nil ] ],
                         json["emails"].map { |e| e.values_at("subject", "status", "drop_reason") }
          end

          test "recent emails say which recipients a reply missed and tie a bounce report to that reply's run" do
            inbox = create(:email_inbox, project: @project)
            binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                               event_type: "email.received", email_inbox: inbox)
            run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
            task = create(:board_task, board: @board, board_column: @column)
            failure = { "status" => "bounced", "detail" => "550 5.1.10 RecipientNotFound" }
            create(:email_message, email_inbox: inbox, direction: "out", status: "bounced", subject: "Re: Review the deck",
                                   to_addresses: [ "ada@example.com" ], cc_addresses: [ "cy@example.org" ], ses_message_id: "ses-1",
                                   workflow_run: run, board_task: task, created_at: 1.minute.ago,
                                   delivery_report: { "ada@example.com" => { "status" => "delivered" }, "cy@example.org" => failure })
            create(:email_message, email_inbox: inbox, status: "dropped", drop_reason: "automatic",
                                   from_address: "mailer-daemon@us-east-2.amazonses.com",
                                   in_reply_to: "ses-1@us-east-2.amazonses.com", delivery_report: { "cy@example.org" => failure })

            get :emails, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id }, as: :json

            assert_response :success
            report, reply = json["emails"]
            assert_equal [ [ "cy@example.org" ], [ run.id, task.number ] ],
                         [ reply["cc"], reply.values_at("workflow_run_id", "board_task_number") ]
            assert_equal [ { "address" => "ada@example.com", "status" => "delivered", "detail" => nil },
                           { "address" => "cy@example.org", "status" => "bounced", "detail" => "550 5.1.10 RecipientNotFound" } ],
                         reply["recipients"]
            assert_equal [ [ "cy@example.org" ], run.id, task.number ],
                         [ report["recipients"].pluck("address"), report["workflow_run_id"], report["board_task_number"] ]
          end

          test "another workflow's trigger is not this one's to rotate" do
            other = create(:workflow, scope: @project)
            binding = create(:trigger_binding, project: @project, workflow: other, created_by: @user,
                                               event_type: "email.received", email_inbox: create(:email_inbox, project: @project))

            post :rotate_email_address, params: { project_id: @project.id, workflow_id: @workflow.id, id: binding.id }, as: :json

            assert_response :not_found
          end
        end
      end
    end
  end
end
