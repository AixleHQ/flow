# frozen_string_literal: true

require "test_helper"

# Starting a workflow yourself from Slack: the Run workflow shortcut, its modal,
# and the slash command (docs/design/teams-integration.md §21).
class Webhooks::SlackRunActionTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  SECRET = "app-signing-secret"

  setup do
    Settings.stubs(:slack).returns(Hashie::Mash.new(client_id: "123.456", client_secret: "s3cret", signing_secret: SECRET,
                                                    scopes: "chat:write,commands"))
    stub_slack_client!
    @user = create(:user, :with_company, name: "Ada Lovelace")
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company, name: "Sales Ops")
    @workflow = create(:workflow, scope: @project, name: "Weekly Digest")
    create(:step, workflow: @workflow, name: "Render", position: 1, allow_non_interactive: true)
    @integration = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "Acme",
                                       status: :active, settings: { "team_id" => "T1" })
    @integration.update!(credentials_data: { "bot_token" => "xoxb-1" })
    create(:webhook_endpoint, slug: "slack-team-T1", provider: :slack, verification_strategy: :slack_v0, project: nil,
                              company: @company, config: { "integration_id" => @integration.id, "team_id" => "T1" })
  end

  def link!
    ChatIdentity.create!(provider: "slack", workspace_id: "T1", external_user_id: "U1", user: @user,
                         proof: "slack_sign_in", linked_at: Time.current)
  end

  def signed_post(path, form)
    raw = URI.encode_www_form(form)
    ts = Time.current.to_i.to_s
    signature = "v0=#{OpenSSL::HMAC.hexdigest('SHA256', SECRET, "v0:#{ts}:#{raw}")}"
    post path, params: raw, headers: { "X-Slack-Request-Timestamp" => ts, "X-Slack-Signature" => signature,
                                       "CONTENT_TYPE" => "application/x-www-form-urlencoded" }
  end

  def interaction(payload) = signed_post(slack_interactions_webhook_path, payload: payload.to_json)

  def shortcut
    interaction(type: "message_action", callback_id: "run_workflow", trigger_id: "tr1", team: { id: "T1" },
                user: { id: "U1" }, channel: { id: "C1" },
                message: { ts: "1700000000.000100", text: "Customer Acme asks for the Q3 digest" })
  end

  def submission(view)
    interaction(type: "view_submission", team: { id: "T1" }, user: { id: "U1" },
                view: { id: "V1", callback_id: "run_workflow", private_metadata: view["private_metadata"],
                        state: { values: { workflow: { workflow: { selected_option: { value: "#{@project.id}:#{@workflow.id}" } } },
                                           notes: { notes: { value: "for the board" } } } } })
  end

  test "a button click is stored once and handed to the trigger pipeline after the answer" do
    click = { type: "block_actions", team: { id: "T1" }, user: { id: "U1" }, token: "legacy-verification-token",
              response_url: "https://hooks.slack.com/actions/T1/1/secret", trigger_id: "1.2.3",
              container: { type: "message", channel_id: "C1", message_ts: "1700000000.000100" },
              actions: [ { type: "button", action_id: "review_approve", block_id: "b1", value: "pr=42",
                           action_ts: "1700000100.000001" } ] }

    assert_enqueued_jobs 1, only: Webhooks::ProcessEventJob do
      2.times { interaction(click) }
    end

    assert_response :ok
    received = ReceivedWebhook.sole
    assert_equal [ "slack", "received", "review_approve" ],
                 [ received.event_type, received.status, received.raw_payload.dig("actions", 0, "action_id") ]
    assert_empty received.raw_payload.slice("token", "response_url", "trigger_id")
  end

  test "a request Slack did not sign is refused" do
    post slack_interactions_webhook_path, params: { payload: "{}" }

    assert_response :unauthorized
  end

  test "a person not linked yet is shown the link instead of the workflows" do
    shortcut

    assert_response :ok
    button = fake_slack.last_opened_view.dig("blocks", 1, "elements", 0)
    claim = Slack::AccountLink.claim(URI.parse(button["url"]).path.split("/").last)
    assert_equal [ "T1", "U1" ], claim.values_at("team", "user")
  end

  test "the shortcut's modal starts the workflow as the linked person, in that message's thread" do
    link!
    shortcut
    view = fake_slack.last_opened_view
    assert_equal [ "Weekly Digest — Sales Ops" ], view.dig("blocks", 0, "element", "options").map { |o| o.dig("text", "text") }
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    WorkflowService.expects(:enqueue).with(has_entries(
      user: @user, shared_context: has_entries("chat" => has_entries(
        "provider" => "slack", "thread_id" => "1700000000.000100",
        "text" => "Customer Acme asks for the Q3 digest\n\nNotes: for the board",
        "url" => "https://slack.com/archives/C1/p1700000000000100"
      ))
    )).once.returns(run)
    WorkflowService.stubs(:dispatch_or_leave_to_relay)

    submission(view)

    assert_response :ok
    assert_equal({}, response.parsed_body)
    dispatch = TriggerDispatch.find_by!(workflow_run: run)
    assert Chat::RunStatusReporter.applies?(dispatch, "running")
  end

  test "/aixle run opens the modal and the run opens its own thread; a refused start takes it back" do
    link!
    signed_post(slack_commands_webhook_path, command: "/aixle", text: "run", team_id: "T1", user_id: "U1",
                                             channel_id: "C1", trigger_id: "tr2")
    view = fake_slack.last_opened_view
    WorkflowService.expects(:enqueue).returns(WorkflowRun.new)

    submission(view)

    opening = fake_slack.posted_messages.sole
    assert_equal [ "C1", ":arrow_forward: <@U1> started *Weekly Digest*", true ],
                 opening.values_at(:channel, :text, :in_interaction)
    assert_match(/Weekly Digest did not start/, response.parsed_body.dig("errors", "workflow"))
    assert_empty fake_slack.deleted_messages, "the answer must not wait for the deletion"
    perform_enqueued_jobs(only: Slack::DeleteMessageJob)
    assert_equal [ "xoxb-1", "C1", opening[:ts] ], fake_slack.last_deleted_message.values_at(:token, :channel, :ts)
  end

  test "a Slack that does not answer is not taken for a channel without the bot" do
    link!
    signed_post(slack_commands_webhook_path, command: "/aixle", text: "run", team_id: "T1", user_id: "U1",
                                             channel_id: "C1", trigger_id: "tr2")
    fake_slack.send_error = Slack::Client::Unreachable.new

    assert_no_difference("WorkflowRun.count") { submission(fake_slack.opened_views.last[:view]) }

    assert_match "Slack did not answer, so the run was not started", response.body
    assert_no_match "Invite it to the channel", response.body
    assert_no_enqueued_jobs only: Slack::DeleteMessageJob
  end

  test "/aixle run says so when Slack does not open the window" do
    link!
    fake_slack.stubs(:open_view).raises(Slack::Client::Unreachable)

    signed_post(slack_commands_webhook_path, command: "/aixle", text: "run", team_id: "T1", user_id: "U1",
                                             channel_id: "C1", trigger_id: "tr2")

    assert_equal [ "ephemeral", "Slack did not open the window. Try again." ], response.parsed_body.values_at("response_type", "text")
  end

  test "Slack's certificate check on the command URL is answered, and nothing else is done" do
    post slack_commands_webhook_path, params: { ssl_check: "1", token: "legacy-verification-token" }

    assert_response :ok
    assert_empty response.body
    assert_empty fake_slack.opened_views
    assert_equal 0, ReceivedWebhook.count
  end

  test "an unsigned command is refused" do
    post slack_commands_webhook_path, params: { command: "/aixle", text: "status", team_id: "T1", user_id: "U1" }

    assert_response :unauthorized
  end

  test "/aixle status lists, only to the asker, the runs started in the channel" do
    link!
    create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user, shared_context: {
      "chat" => { "provider" => "slack", "conversation" => { "id" => "C1", "type" => "channel" } }
    })

    signed_post(slack_commands_webhook_path, command: "/aixle", text: "status", team_id: "T1", user_id: "U1", channel_id: "C1")

    assert_equal "ephemeral", response.parsed_body["response_type"]
    assert_includes response.parsed_body.dig("blocks", 0, "text", "text"), ":arrow_forward: Running — *Weekly Digest*"
  end
end
