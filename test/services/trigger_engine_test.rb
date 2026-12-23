# frozen_string_literal: true

require "test_helper"

class TriggerEngineTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    @workflow = create(:workflow, scope: @project)
  end

  # A Slack message through the company's install, from the channel the
  # factory's chat triggers listen in.
  def slack_message(data = {})
    { "provider" => "slack", "channel" => ChatChannelTestHelper::SLACK_CHANNEL,
      "integration_id" => Integration.where(company: @company, provider: :slack).pick(:id) }.merge(data)
  end

  # == publish + dispatch (Slack / webhook path) ==

  test "publish dispatches to a matching binding and starts its workflow" do
    create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message", filter_predicate: { "channel" => "C1" })

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: @workflow, mode: :non_interactive, user: @user)
    ).once.returns(build(:workflow_run))

    TriggerEngine.publish(
      event_type: "chat.message", source: "slack:test", subject: "C1",
      data: slack_message("channel" => "C1", "text" => "hi"), project: @project, dedup_key: "evt-1"
    )

    assert_equal 1, TriggerEvent.where(event_type: "chat.message").count
    assert_equal 1, TriggerDispatch.count
  end

  test "publish does not start a workflow when the predicate does not match" do
    create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message", filter_predicate: { "channel" => "C1" })

    WorkflowService.expects(:enqueue).never
    Slack::HelpResponder.expects(:call).once.returns(true)

    TriggerEngine.publish(
      event_type: "chat.message", source: "slack:test",
      data: slack_message("channel" => "OTHER"), project: @project, dedup_key: "evt-2"
    )
  end

  test "publish replies with help when Slack text is /help and does not start a workflow" do
    create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message", filter_predicate: { "channel" => "C1" })

    WorkflowService.expects(:enqueue).never
    Slack::HelpResponder.expects(:call).once.returns(true)

    TriggerEngine.publish(
      event_type: "chat.message", source: "slack:test",
      data: slack_message("channel" => "C1", "text" => "<@B0T> /help"), project: @project, dedup_key: "evt-help"
    )
  end

  test "publish replies with help when no Slack binding matches" do
    create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message",
      filter_predicate: { "channel" => "C1", "text" => { "op" => "contains", "value" => "ship" } })

    WorkflowService.expects(:enqueue).never
    Slack::HelpResponder.expects(:call).once.returns(true)

    TriggerEngine.publish(
      event_type: "chat.message", source: "slack:test",
      data: slack_message("channel" => "C1", "text" => "<@B0T>"), project: @project, dedup_key: "evt-bare"
    )
  end

  test "publish still starts a matching Slack binding and does not help" do
    create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message",
      filter_predicate: { "channel" => "C1", "text" => { "op" => "contains", "value" => "ship" } })

    WorkflowService.expects(:enqueue).once.returns(build(:workflow_run))
    Slack::HelpResponder.expects(:call).never

    TriggerEngine.publish(
      event_type: "chat.message", source: "slack:test",
      data: slack_message("channel" => "C1", "text" => "<@B0T> please ship it"), project: @project, dedup_key: "evt-ship"
    )
  end

  test "publish is idempotent on dedup_key — a redelivered event starts the workflow once" do
    create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message", filter_predicate: {})

    WorkflowService.expects(:enqueue).once.returns(build(:workflow_run))

    2.times do
      TriggerEngine.publish(
        event_type: "chat.message", source: "slack:test",
        data: slack_message("channel" => "C1"), project: @project, dedup_key: "same-key"
      )
    end

    assert_equal 1, TriggerEvent.where(dedup_key: "same-key").count
    assert_equal 1, TriggerDispatch.count
  end

  test "dispatch is a no-op when the event has no project (tenant) scope" do
    WorkflowService.expects(:enqueue).never

    event = TriggerEngine.publish(
      event_type: "chat.message", source: "slack:test",
      data: slack_message("channel" => "C1"), project: nil, dedup_key: "evt-3"
    )

    assert event.persisted?
  end

  test "a binding with a cooldown starts one run per window and records the rest as skipped" do
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                             event_type: "chat.message", cooldown_seconds: 60)
    WorkflowService.expects(:enqueue).once.returns(create(:workflow_run, workflow: @workflow, project: @project, user: @user))

    %w[evt-1 evt-2].each do |key|
      TriggerEngine.publish(event_type: "chat.message", source: "slack:test", data: slack_message, project: @project, dedup_key: key)
    end

    assert_equal %w[skipped started], TriggerDispatch.order(:status).pluck(:status)
    assert_equal({ "reason" => "cooldown" }, TriggerDispatch.find_by(status: "skipped").detail)
    announced = enqueued_jobs.select { |job| job["job_class"] == "Triggers::ReportRunTransitionJob" }.map { |job| job["arguments"] }
    assert_equal [ [ TriggerDispatch.find_by(status: "started").id, "dispatched" ],
                   [ TriggerDispatch.find_by(status: "skipped").id, "skipped" ] ], announced
  end

  test "a webhook's own url, provider and actor fields stay in the card it creates" do
    column = create(:board_column, board: create(:board, project: @project))
    binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: "webhook.ci",
                                       subject_policy: "create_task", subject_column: column)
    event = TriggerEvent.new(event_type: "webhook.ci", source: "generic:wh-1",
                             data: { "url" => "https://ci.test/42", "provider" => "jenkins", "actor" => "bot" })

    body = TriggerEngine.send(:render_subject_body, event, binding.event_type)

    assert_includes body, "https://ci.test/42"
    assert_includes body, "jenkins"
  end

  test "a replayed event decides nothing new and announces nothing" do
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: "chat.message")
    WorkflowService.expects(:enqueue).once.returns(create(:workflow_run, workflow: @workflow, project: @project, user: @user))
    event = TriggerEngine.publish(event_type: "chat.message", source: "slack:test", data: slack_message, project: @project, dedup_key: "e1")
    clear_enqueued_jobs

    TriggerEngine.dispatch(event)

    assert_no_enqueued_jobs(only: Triggers::ReportRunTransitionJob)
  end

  test "a binding starts again once its cooldown has passed" do
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                             event_type: "chat.message", cooldown_seconds: 60)
    WorkflowService.expects(:enqueue).twice.returns(create(:workflow_run, workflow: @workflow, project: @project, user: @user))

    TriggerEngine.publish(event_type: "chat.message", source: "slack:test", data: slack_message, project: @project, dedup_key: "evt-1")
    travel 61.seconds do
      TriggerEngine.publish(event_type: "chat.message", source: "slack:test", data: slack_message, project: @project, dedup_key: "evt-2")
    end

    assert_equal %w[started started], TriggerDispatch.pluck(:status)
  end

  # One tick of a schedule, as Activities::Workflow::FireScheduleTriggerActivity fires it.
  def schedule_tick(binding, key)
    event = TriggerEngine.record_event(event_type: TriggerBinding::SCHEDULE_EVENT_TYPE, source: "schedule_trigger:#{binding.id}",
                                       subject: binding.id, data: { "trigger_binding_id" => binding.id }, project: @project,
                                       dedup_key: key, relay_state: "dispatched")
    TriggerEngine.fire_for_binding(binding: binding, event: event, actor: @user)
  end

  def schedule_binding(skip_while_running:)
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: "schedule.fired",
                             schedule_config: { "cron" => "*/10 * * * *", "skip_while_running" => skip_while_running })
  end

  test "a schedule that skips while running starts nothing until the run it started has ended" do
    binding = schedule_binding(skip_while_running: true)
    first = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    second = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "pending")
    WorkflowService.expects(:enqueue).twice.returns(first).then.returns(second)

    assert_equal first, schedule_tick(binding, "tick-1")
    assert_nil schedule_tick(binding, "tick-2")
    first.update!(state: "completed")
    assert_equal second, schedule_tick(binding, "tick-3")
    assert_nil schedule_tick(binding, "tick-4")

    assert_equal %w[started skipped started skipped], TriggerDispatch.order(:id).pluck(:status)
    assert_equal [ { "reason" => TriggerEngine::SKIP_PREVIOUS_RUN_ACTIVE } ] * 2,
                 TriggerDispatch.where(status: "skipped").order(:id).map(&:detail)
  end

  test "a run the schedule did not start does not hold it back" do
    binding = schedule_binding(skip_while_running: true)
    create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    WorkflowService.expects(:enqueue).once.returns(create(:workflow_run, workflow: @workflow, project: @project, user: @user))

    assert_not_nil schedule_tick(binding, "tick-1")
  end

  test "a schedule left to overlap starts a run on every tick" do
    binding = schedule_binding(skip_while_running: false)
    running = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    WorkflowService.expects(:enqueue).twice.returns(running)

    schedule_tick(binding, "tick-1")
    schedule_tick(binding, "tick-2")

    assert_equal %w[started started], TriggerDispatch.pluck(:status)
  end

  test "fire_for_binding does not start a run without an actor" do
    binding = create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user, event_type: "chat.message")
    binding.update_column(:created_by_id, nil)
    event = create(:trigger_event, event_type: "chat.message", project: @project)

    WorkflowService.expects(:enqueue).never

    assert_nil TriggerEngine.fire_for_binding(binding: binding, event: event)
  end

  # == record_event ==

  test "record_event persists a normalized event without dispatching" do
    create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user, event_type: "chat.message")

    WorkflowService.expects(:enqueue).never

    event = TriggerEngine.record_event(
      event_type: "chat.message", source: "internal",
      data: { "k" => "v" }, project: @project
    )

    assert event.persisted?
    assert_equal({ "k" => "v" }, event.data)
    assert_equal 0, TriggerDispatch.count
  end

  # == legacy column-binding reflection ==

  test "fire_for_column_binding records an event and starts the bound workflow" do
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    binding = ColumnWorkflowBinding.create!(
      board_column: column, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0
    )
    task = create(:board_task, board: board, board_column: column)

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: @workflow, task: task, mode: :non_interactive, source: :trigger)
    ).once.returns(build(:workflow_run))

    TriggerEngine.fire_for_column_binding(binding: binding, task: task, actor: @user)

    assert TriggerEvent.exists?(event_type: "board.column.auto_triggered", board_task_id: task.id)
    assert_equal 1, TriggerDispatch.count
  end

  # The binding predates the step whose auto-run is off — the order the save-time
  # rule cannot see.
  test "a column trigger the workflow refuses tells the card why, once" do
    board = create(:board, project: @project)
    column = create(:board_column, board: board, name: "In Dev")
    binding = ColumnWorkflowBinding.create!(
      board_column: column, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0
    )
    create(:step, workflow: @workflow, name: "Review by hand")
    create(:agent_credential, user: @user, company: @company)
    task = create(:board_task, board: board, board_column: column)

    TriggerEngine.fire_for_column_binding(binding: binding, task: task, actor: @user)
    event = TriggerEvent.find_by!(event_type: TriggerEngine::COLUMN_EVENT_TYPE, board_task_id: task.id)
    event.update!(relay_state: "pending")
    TriggerEngine.dispatch_pending(event)

    assert_empty WorkflowRun.where(board_task: task)
    assert_equal "skipped", TriggerDispatch.find_by!(trigger_event: event).status
    comments = task.task_comments.where(author_type: :system).pluck(:body)
    assert_equal 1, comments.size
    assert_match(/\AThe "In Dev" column trigger did not start workflow "#{Regexp.escape(@workflow.name)}": .*Review by hand.*\. Turn on auto-run for those steps, or make the trigger manual\.\z/,
                 comments.first)
  end

  # == relay / outbox dispatch_pending ==

  test "dispatch_pending marks the event dispatched and is a no-op on re-call" do
    create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message", filter_predicate: {})
    event = create(:trigger_event, event_type: "chat.message", project: @project, relay_state: "pending",
                                   source: "slack:test", data: slack_message)

    WorkflowService.expects(:enqueue).once.returns(build(:workflow_run))

    TriggerEngine.dispatch_pending(event)
    assert_equal "dispatched", event.reload.relay_state

    # Already dispatched → re-call does nothing (no second start).
    TriggerEngine.dispatch_pending(event)
    assert_equal 1, TriggerDispatch.count
  end

  test "dispatch_pending leaves an event another router is routing" do
    create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message", filter_predicate: {})
    event = create(:trigger_event, event_type: "chat.message", project: @project, relay_state: "dispatching",
                                   source: "slack:test", data: slack_message)

    WorkflowService.expects(:enqueue).never

    assert_equal [], TriggerEngine.dispatch_pending(event)
    assert_equal "dispatching", event.reload.relay_state
  end

  test "a help request routed again after a crash is answered once" do
    Slack::HelpResponder.expects(:call).once.returns(true)

    event = TriggerEngine.publish(
      event_type: "chat.message", source: "slack:test",
      data: slack_message("channel" => "C1", "text" => "<@B0T> /help"), project: @project, dedup_key: "evt-help-again"
    )
    # Left as a crash before the event was marked dispatched would leave it.
    event.update_columns(relay_state: "pending")
    TriggerEngine.dispatch_pending(event)

    assert_equal "dispatched", event.reload.relay_state
  end

  test "a router that outlives its lease leaves the event to the router that took it over" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    event = create(:trigger_event, event_type: TriggerEngine::COLUMN_EVENT_TYPE, project: @project, board_task: task,
                                   actor: @user, data: { "workflow_id" => @workflow.id }, relay_state: "pending")
    taken_over_at = 1.minute.from_now.change(usec: 0)
    # The router fails after its lease ran out and another router took the event.
    outlived = lambda do |_event|
      TriggerEvent.where(id: event.id).update_all(relay_state: "dispatching", relay_claimed_at: taken_over_at)
      raise StandardError, "database gone"
    end
    started = ->(**) { build(:workflow_run) }

    WorkflowService.stub(:enqueue, started) do
      Chat.stub(:scrubbed_attributes, outlived) { TriggerEngine.dispatch_pending(event) }
    end

    event.reload
    assert_equal [ "dispatching", 0, taken_over_at ], [ event.relay_state, event.relay_attempts, event.relay_claimed_at ]

    # The router finishes after the other one took the event over.
    finished = lambda do |**|
      TriggerEvent.where(id: event.id).update_all(relay_state: "dispatching", relay_claimed_at: taken_over_at)
      build(:workflow_run)
    end
    event.update_columns(relay_state: "pending")
    TriggerDispatch.delete_all

    WorkflowService.stub(:enqueue, finished) { TriggerEngine.dispatch_pending(event) }

    assert_equal [ "dispatching", nil ], event.reload.values_at(:relay_state, :dispatched_at)
  end

  test "a message that is no command is routed to its trigger without a reply claim" do
    create(:trigger_binding,
      project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message", filter_predicate: { "channel" => "C1" })

    WorkflowService.expects(:enqueue).once.returns(build(:workflow_run))

    TriggerEngine.publish(
      event_type: "chat.message", source: "slack:test",
      data: slack_message("channel" => "C1", "text" => "ship it"), project: @project, dedup_key: "evt-no-command"
    )

    assert_empty TriggerDispatch.where(source: TriggerEngine::CHAT_REPLY_SOURCE)
  end

  test "routing keeps what a personal data erasure wrote into the event meanwhile" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    event = create(:trigger_event, event_type: TriggerEngine::COLUMN_EVENT_TYPE, project: @project, board_task: task,
                                   actor: @user, relay_state: "pending",
                                   data: { "workflow_id" => @workflow.id, "author" => "Pat Example" })
    erased = { "workflow_id" => @workflow.id, "author" => "Former user" }
    erasing = lambda do |**|
      TriggerEvent.where(id: event.id).update_all(data: erased)
      build(:workflow_run)
    end

    WorkflowService.stub(:enqueue, erasing) { TriggerEngine.dispatch_pending(event) }

    assert_equal [ "dispatched", erased ], event.reload.values_at(:relay_state, :data)
  end

  test "two routers on one help request at a time answer it once" do
    event = nil
    answers = 0
    help = lambda do |_event|
      answers += 1
      # A second router takes the event while the first is still answering.
      event.update_columns(relay_state: "pending")
      TriggerEngine.dispatch_pending(TriggerEvent.find(event.id))
      true
    end

    Slack::HelpResponder.stub(:call, help) do
      event = TriggerEngine.record_event(
        event_type: "chat.message", source: "slack:test", project: @project,
        data: slack_message("channel" => "C1", "text" => "<@B0T> /help")
      )
      TriggerEngine.dispatch_pending(event)
    end

    assert_equal 1, answers
    assert_equal "dispatched", event.reload.relay_state
  end

  test "an answer that raises is retried, and answered once it goes through" do
    Slack::HelpResponder.expects(:call).twice.raises(StandardError, "Slack unavailable").then.returns(true)

    event = TriggerEngine.publish(
      event_type: "chat.message", source: "slack:test",
      data: slack_message("channel" => "C1", "text" => "<@B0T> /help"), project: @project, dedup_key: "evt-help-raises"
    )
    assert_equal [ "pending", 1 ], event.reload.values_at(:relay_state, :relay_attempts)
    assert_equal 0, TriggerDispatch.count

    TriggerEngine.dispatch_pending(event)

    assert_equal "dispatched", event.reload.relay_state
    assert_equal [ TriggerEngine::CHAT_REPLY_SOURCE ], TriggerDispatch.pluck(:source)
  end

  test "fire_workflow resumes a dispatch left matched-but-unstarted (crash recovery)" do
    event = create(:trigger_event, event_type: TriggerEngine::COLUMN_EVENT_TYPE, project: @project)
    # Simulate a crash after the ledger insert but before WorkflowService.start:
    # the dispatch row exists with status "matched" and no run.
    TriggerDispatch.create!(
      trigger_event: event, source: "column_workflow_binding",
      dedup_key: "event:#{event.id}:column_workflow_binding", status: "matched"
    )

    run = build(:workflow_run)
    WorkflowService.expects(:enqueue).once.returns(run)

    result = TriggerEngine.fire_workflow(
      workflow: @workflow, project: @project, task: nil, actor: @user,
      event: event, source: "column_workflow_binding"
    )

    assert_equal run, result
    assert_equal 1, TriggerDispatch.count
  end

  test "fire_workflow does not restart a dispatch that already produced a run" do
    event = create(:trigger_event, event_type: TriggerEngine::COLUMN_EVENT_TYPE, project: @project)
    existing_run = create(:workflow_run, project: @project, workflow: @workflow, user: @user)
    TriggerDispatch.create!(
      trigger_event: event, source: "column_workflow_binding",
      dedup_key: "event:#{event.id}:column_workflow_binding",
      status: "started", workflow_run: existing_run
    )

    WorkflowService.expects(:enqueue).never

    assert_equal existing_run, TriggerEngine.fire_workflow(
      workflow: @workflow, project: @project, task: nil, actor: @user,
      event: event, source: "column_workflow_binding"
    )
  end

  # == subject_policy ==

  # A generic webhook's data is the sender's own request body.
  test "a webhook cannot hand the run another tenant's assets or reach a Slack integration" do
    binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
      event_type: "webhook.received", subject_policy: :none)
    own = create(:asset, scope: @project)
    other_company = create(:company)
    foreign = create(:asset, scope: other_company)
    slack = Integration.create!(provider: :slack, company: other_company, name: "Theirs", status: :active)
    event = create(:trigger_event, event_type: "webhook.received", source: "generic:wh-test", project: @project,
      data: { "input_asset_ids" => [ own.id, foreign.id ], "integration_id" => slack.id,
              "files" => [ { "id" => "F1", "url_private" => "https://files.slack.com/x" } ] })

    Slack::FileIngestor.expects(:new).never
    WorkflowService.expects(:enqueue).with(has_entries(input_asset_ids: [ own.id ])).once.returns(build(:workflow_run))

    TriggerEngine.fire_for_binding(binding: binding, event: event)
  end

  test "subject_policy none starts a task-less project run" do
    binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message", subject_policy: :none)
    event = create(:trigger_event, event_type: "chat.message", project: @project)

    WorkflowService.expects(:enqueue).with(has_entries(task: nil, workflow: @workflow)).once.returns(build(:workflow_run))

    TriggerEngine.fire_for_binding(binding: binding, event: event)
  end

  test "subject_policy create_task creates a card in the subject column and runs on it" do
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
      event_type: "chat.message", subject_policy: :create_task, subject_column: column,
      subject_title_template: "Triage: {{text}}")
    event = create(:trigger_event, event_type: "chat.message", project: @project, data: { "text" => "fix login" })

    WorkflowService.expects(:enqueue).with(has_entries(workflow: @workflow)).once.returns(build(:workflow_run))

    assert_difference -> { BoardTask.count }, 1 do
      TriggerEngine.fire_for_binding(binding: binding, event: event)
    end

    task = BoardTask.order(:id).last
    assert_equal column.id, task.board_column_id
    assert_equal "Triage: fix login", task.title
  end

  test "subject_policy existing_task uses the event's task" do
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    task = create(:board_task, board: board, board_column: column)
    binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
      event_type: "webhook.received", subject_policy: :existing_task)
    event = create(:trigger_event, event_type: "webhook.received", project: @project, board_task: task)

    WorkflowService.expects(:enqueue).with(has_entries(task: task, workflow: @workflow)).once.returns(build(:workflow_run))

    TriggerEngine.fire_for_binding(binding: binding, event: event)
  end
end
