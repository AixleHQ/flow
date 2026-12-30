# frozen_string_literal: true

require "test_helper"

# A click on a Slack button an agent posted, from Slack's delivery to the run it
# starts (docs/design/chat-button-triggers.md). Two companies share workspace T1
# and channel C0SHARED01, as in Chat::WorkspaceRouterTest.
class Chat::ActionRouterTest < ActiveJob::TestCase
  CHANNEL = "C0SHARED01"
  MESSAGE_TS = "1700000000.000100"

  setup do
    stub_slack_client!.channel_names = { CHANNEL => "reviews" }
    @acme = company_with_slack("Acme")
    @globex = company_with_slack("Globex")
    @endpoint = WebhookEndpoint.find_by!(slug: "slack-team-T1")
    board = create(:board, project: @acme[:project])
    @task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    @posting_run = create(:workflow_run, workflow: @acme[:workflow], project: @acme[:project], board_task: @task)
    ChatMessage.record!(conversation: @acme[:channel], message_id: MESSAGE_TS, company_id: @acme[:company].id,
                        project_id: @acme[:project].id, workflow_run_id: @posting_run.id)
    @started = create(:workflow_run, workflow: @acme[:workflow], project: @acme[:project])
    WorkflowService.stubs(:dispatch_or_leave_to_relay)
  end

  def company_with_slack(name)
    owner = create(:user, :with_company)
    company = owner.companies.first
    company.update!(name: name)
    project = create(:project, owner: owner, company: company, name: "#{name} ops")
    workflow = create(:workflow, scope: project, name: "#{name} apply")
    create(:step, workflow: workflow, allow_non_interactive: true)
    fake_slack.team_id = "T1"
    install = Slack::IntegrationService.new(company: company, connected_by: owner).create_from_oauth(code: SecureRandom.hex)
    channel = connect_chat_channel(company: company, integration: install, external_id: CHANNEL, name: "reviews")
    { company: company, owner: owner, project: project, workflow: workflow, install: install, channel: channel }
  end

  def button_trigger(tenant, action_id = "review_approve", **attrs)
    create(:trigger_binding, project: tenant[:project], workflow: tenant[:workflow], created_by: tenant[:owner],
                             event_type: Chat::ACTION_EVENT_TYPE, chat_conversation: tenant[:channel],
                             filter_predicate: { "action.id" => action_id }, status_reporting: "lifecycle", **attrs)
  end

  def link(user, slack_user = "U0PERSON1")
    ChatIdentity.create!(provider: "slack", workspace_id: "T1", external_user_id: slack_user, user: user,
                         proof: "slack_sign_in", linked_at: Time.current)
  end

  def buttons
    [ { "type" => "button", "action_id" => "review_approve", "value" => "pr=42", "style" => "primary",
        "text" => { "type" => "plain_text", "text" => "Approve" } },
      { "type" => "button", "action_id" => "review_decline", "value" => "pr=42",
        "text" => { "type" => "plain_text", "text" => "Decline" } },
      { "type" => "button", "action_id" => "open_pr", "url" => "https://example.com/pr/42",
        "text" => { "type" => "plain_text", "text" => "Open" } } ]
  end

  # A block_actions payload as Slack sends it for a click on a message button.
  def click(action_id = "review_approve", user: "U0PERSON1", ts: MESSAGE_TS, label: "Approve")
    action_ts = "1700000100.#{SecureRandom.random_number(10**6)}"
    payload = {
      "type" => "block_actions", "team" => { "id" => "T1", "domain" => "acme" },
      "user" => { "id" => user, "username" => "person", "team_id" => "T1" },
      "container" => { "type" => "message", "message_ts" => ts, "channel_id" => CHANNEL, "is_ephemeral" => false },
      "channel" => { "id" => CHANNEL, "name" => "reviews" },
      "message" => { "type" => "message", "ts" => ts, "text" => "Review PR 42", "bot_id" => "B00000000",
                     "blocks" => [ { "type" => "section", "block_id" => "intro", "text" => { "type" => "mrkdwn", "text" => "PR 42" } },
                                   { "type" => "actions", "block_id" => "review_42", "elements" => buttons } ] },
      "actions" => [ { "type" => "button", "action_id" => action_id, "block_id" => "review_42", "value" => "pr=42",
                       "text" => { "type" => "plain_text", "text" => label }, "action_ts" => action_ts } ],
      "response_url" => "https://hooks.slack.com/actions/T1/1/x", "trigger_id" => "1.2.3"
    }
    received = ReceivedWebhook.create!(webhook_endpoint: @endpoint, idempotency_key: "click:#{action_ts}", event_type: "slack",
                                       raw_payload: payload)
    Webhooks::ProcessEventJob.perform_now(received.id)
  end

  def ephemeral_texts = fake_slack.ephemeral_messages.map { |m| m[:text] }

  test "a click starts the posting project's button trigger with the click, the clicker and the posting run" do
    binding = button_trigger(@acme, subject_policy: "existing_task")
    link(@acme[:owner])
    received = nil
    WorkflowService.expects(:enqueue).once.with { |**args| received = args }.returns(@started)

    click

    assert_equal @acme[:project], received[:project]
    assert_equal @task, received[:task]
    chat = received[:shared_context]["chat"]
    assert_equal({ "id" => "review_approve", "block_id" => "review_42", "value" => "pr=42", "label" => "Approve" },
                 chat["action"].except("clicked_at"))
    assert_equal @acme[:owner].id, chat["aixle_user_id"]
    assert_equal @posting_run.id, chat.dig("origin", "workflow_run_id")
    assert_equal({ "id" => CHANNEL, "type" => "channel" }, chat["conversation"])
    event = TriggerEvent.find_by!(event_type: Chat::ACTION_EVENT_TYPE)
    assert_equal [ @acme[:company].id, @acme[:project].id ], [ event.company_id, event.project_id ]
    assert_equal binding.id, TriggerDispatch.sole.trigger_binding_id
  end

  test "the first click closes the button block: the message shows who chose what, and later clicks are refused" do
    button_trigger(@acme)
    button_trigger(@acme, "review_decline")
    link(@acme[:owner])
    WorkflowService.expects(:enqueue).once.returns(@started)

    click
    click("review_decline", label: "Decline")

    redraw = fake_slack.updated_messages.sole
    assert_equal [ CHANNEL, MESSAGE_TS ], [ redraw[:channel], redraw[:ts] ]
    assert_equal %w[section context], redraw[:blocks].map { |b| b["type"] }
    assert_match(/<@U0PERSON1> chose \*Approve\* · <.+\|run ##{@started.id}>/, redraw[:blocks].last.dig("elements", 0, "text"))
    decision = ChatMessage.find_by!(message_id: MESSAGE_TS).decision("review_42")
    assert_equal [ "review_approve", "U0PERSON1", @started.id ], decision.values_at("action", "by", "run_id")
    assert_equal [ "<@U0PERSON1> already chose *Approve* here." ], ephemeral_texts
  end

  test "with lock_buttons off every click starts a run and the buttons stay" do
    button_trigger(@acme, lock_buttons: false)
    link(@acme[:owner])
    WorkflowService.expects(:enqueue).twice.returns(@started)

    2.times { click }

    assert_empty fake_slack.updated_messages
    assert_empty ChatMessage.find_by!(message_id: MESSAGE_TS).decisions
  end

  test "a click reaches only the company whose run posted the message, whatever the other company listens for" do
    button_trigger(@globex)
    link(@globex[:owner])
    WorkflowService.expects(:enqueue).never

    click

    assert_empty TriggerEvent.where(event_type: Chat::ACTION_EVENT_TYPE)
    assert_equal [ Chat::ActionRouter::NOT_CONNECTED ], ephemeral_texts
  end

  test "a click on a message no run posted is ignored without a word" do
    button_trigger(@acme)
    WorkflowService.expects(:enqueue).never

    click(ts: "1700000000.999999")

    assert_empty fake_slack.ephemeral_messages
    assert_empty TriggerEvent.where(event_type: Chat::ACTION_EVENT_TYPE)
  end

  test "a link button needs no trigger and gets no answer" do
    WorkflowService.expects(:enqueue).never

    click("open_pr", label: "Open")

    assert_empty fake_slack.ephemeral_messages
  end

  test "a clicker without a linked account is asked to link one, and nothing starts" do
    button_trigger(@acme)
    WorkflowService.expects(:enqueue).never

    click

    message = fake_slack.ephemeral_messages.sole
    assert_equal [ "U0PERSON1", CHANNEL, nil ], message.values_at(:user, :channel, :thread_ts)
    assert_match %r{\ALink your Aixle account to use this button: <https?://.+/integrations/slack/link/.+\|link my Aixle account>\.\z},
                 message[:text]
    assert_empty ChatMessage.find_by!(message_id: MESSAGE_TS).decisions
  end

  test "with anyone allowed, an unlinked clicker starts the run as the trigger's Runs as, named only by Slack id" do
    button_trigger(@acme, clickable_by: "anyone")
    received = nil
    WorkflowService.expects(:enqueue).once.with { |**args| received = args }.returns(@started)

    click

    assert_equal @acme[:owner], received[:user]
    chat = received[:shared_context]["chat"]
    assert_equal({ "id" => "U0PERSON1" }, chat["actor"])
    assert_not chat.key?("aixle_user_id")
    assert_empty fake_slack.ephemeral_messages
  end

  test "a linked person outside the project is refused; anyone may click when the trigger says so" do
    outsider = create(:user, :employee, company: @acme[:company])
    link(outsider)
    button_trigger(@acme)
    WorkflowService.expects(:enqueue).never

    click

    assert_equal [ Chat::ActionRouter::NOT_ALLOWED ], ephemeral_texts

    TriggerBinding.update_all(clickable_by: "anyone")
    WorkflowService.unstub(:enqueue)
    WorkflowService.expects(:enqueue).once.returns(@started)

    click

    assert_equal 1, fake_slack.updated_messages.size
  end

  test "a trigger for one Aixle user offers the account link to an unlinked clicker and refuses a linked one it does not name" do
    button_trigger(@acme, clickable_by: "anyone", filter_predicate: { "action.id" => "review_approve", "aixle_user_id" => @acme[:owner].id })
    WorkflowService.expects(:enqueue).never

    click
    link(create(:user, :employee, company: @acme[:company]), "U0PERSON2")
    click(user: "U0PERSON2")

    assert_match(/\ALink your Aixle account to use this button: /, ephemeral_texts.first)
    assert_equal [ Chat::ActionRouter::NOT_NAMED ], ephemeral_texts.drop(1)

    link(@acme[:owner])
    WorkflowService.unstub(:enqueue)
    WorkflowService.expects(:enqueue).once.returns(@started)

    click

    assert_equal 1, fake_slack.updated_messages.size
  end

  test "a trigger for named Slack accounts refuses anyone else without offering a link that would not help" do
    button_trigger(@acme, filter_predicate: { "action.id" => "review_approve", "actor.id" => { "op" => "in", "value" => %w[U0PERSON2] } })
    WorkflowService.expects(:enqueue).never

    click
    click(user: "U0PERSON2")

    assert_equal Chat::ActionRouter::NOT_NAMED, ephemeral_texts.first
    assert_match(/\ALink your Aixle account to use this button: /, ephemeral_texts.last)
  end

  test "a click that starts nothing gives the buttons back and says so" do
    button_trigger(@acme)
    link(@acme[:owner])
    WorkflowService.expects(:enqueue).once.returns(build(:workflow_run))

    click

    assert_empty ChatMessage.find_by!(message_id: MESSAGE_TS).decisions
    assert_empty fake_slack.updated_messages
    assert_equal [ Chat::ActionRouter::NOT_STARTED ], ephemeral_texts
  end
end
