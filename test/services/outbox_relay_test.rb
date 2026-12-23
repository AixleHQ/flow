# frozen_string_literal: true

require "test_helper"

class OutboxRelayTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    @workflow = create(:workflow, scope: @project)
    @board = create(:board, project: @project)
    @column = create(:board_column, board: @board)
    @task = create(:board_task, board: @board, board_column: @column)
  end

  # A pending column-trigger event as a producer would have recorded it.
  def pending_column_event(created_at: Time.current, attempts: 0)
    create(:trigger_event,
      event_type: TriggerEngine::COLUMN_EVENT_TYPE,
      source: "column_workflow_binding:1",
      data: { "workflow_id" => @workflow.id, "column_id" => @column.id },
      project: @project, board_task: @task, actor: @user,
      relay_state: "pending", relay_attempts: attempts, created_at: created_at)
  end

  test "drain dispatches a pending event stuck past the grace window" do
    event = pending_column_event(created_at: 5.minutes.ago)

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: @workflow, task: @task, user: @user, mode: :non_interactive)
    ).once.returns(build(:workflow_run))

    result = OutboxRelay.drain

    assert_equal 1, result[:swept]
    assert_equal 1, result[:dispatched]
    assert_equal "dispatched", event.reload.relay_state
    assert_not_nil event.dispatched_at
    assert_equal 1, TriggerDispatch.count
  end

  test "drain leaves a fresh pending event alone until the grace window passes" do
    event = pending_column_event(created_at: Time.current)

    WorkflowService.expects(:enqueue).never

    result = OutboxRelay.drain

    assert_equal 0, result[:swept]
    assert_equal "pending", event.reload.relay_state
  end

  test "drain ignores already-dispatched events" do
    create(:trigger_event, event_type: TriggerEngine::COLUMN_EVENT_TYPE,
      project: @project, board_task: @task, actor: @user,
      data: { "workflow_id" => @workflow.id }, relay_state: "dispatched", created_at: 5.minutes.ago)

    WorkflowService.expects(:enqueue).never

    assert_equal 0, OutboxRelay.drain[:swept]
  end

  test "draining the same event twice starts the workflow once (idempotent via dedup)" do
    event = pending_column_event(created_at: 5.minutes.ago)

    WorkflowService.expects(:enqueue).once.returns(build(:workflow_run))

    OutboxRelay.drain
    # Left as a relay that crashed after starting the run but before marking the
    # event dispatched would leave it; the re-dispatch must not re-fire.
    event.update_columns(relay_state: "dispatching")
    travel(TriggerEvent::RELAY_LEASE + 1.second) { OutboxRelay.drain }

    assert_equal 1, TriggerDispatch.count
    assert_equal "dispatched", event.reload.relay_state
  end

  test "drain gives up on events already out of attempts instead of leaving them pending" do
    event = pending_column_event(created_at: 5.minutes.ago, attempts: TriggerEvent::RELAY_MAX_ATTEMPTS + 90)

    WorkflowService.expects(:enqueue).never

    result = OutboxRelay.drain
    assert_equal [ 0, 1 ], result.values_at(:swept, :retired)
    assert_equal "failed", event.reload.relay_state
  end

  test "a failing dispatch is retried with an incremented attempt and left pending" do
    event = pending_column_event(created_at: 5.minutes.ago)

    WorkflowService.expects(:enqueue).raises(StandardError, "database down")

    OutboxRelay.drain

    event.reload
    assert_equal "pending", event.relay_state
    assert_equal 1, event.relay_attempts
    assert_equal "database down", event.relay_error
  end

  test "a drain running while another is routing an event leaves that event alone" do
    event = pending_column_event(created_at: 5.minutes.ago)
    starts = 0
    overlapping = nil
    enqueue = lambda do |**|
      starts += 1
      # Past the grace window, still inside the first drain's lease: the moment a
      # retried relay activity would start while the timed-out one still runs.
      overlapping ||= OutboxRelay.drain(now: TriggerEvent::RELAY_LEASE.from_now - 1.second)
      build(:workflow_run)
    end

    WorkflowService.stub(:enqueue, enqueue) { OutboxRelay.drain }

    assert_equal 1, starts
    assert_equal 0, overlapping[:swept]
    assert_equal "dispatched", event.reload.relay_state
  end

  test "an event whose router died is routed again once its lease runs out" do
    event = pending_column_event(created_at: 10.minutes.ago)
    event.update_columns(relay_state: "dispatching", relay_claimed_at: TriggerEvent::RELAY_LEASE.ago + 1.minute)

    WorkflowService.expects(:enqueue).once.returns(build(:workflow_run))

    assert_equal 0, OutboxRelay.drain[:swept]
    travel(2.minutes) { assert_equal 1, OutboxRelay.drain[:dispatched] }
    assert_equal "dispatched", event.reload.relay_state
  end

  test "a failing event waits longer after each failure" do
    event = pending_column_event(created_at: 5.minutes.ago)
    WorkflowService.stubs(:enqueue).raises(StandardError, "database down")

    freeze_time do
      OutboxRelay.drain
      assert_equal 1.minute.from_now, event.reload.next_attempt_at

      travel(30.seconds)
      assert_equal 0, OutboxRelay.drain[:swept]

      travel(30.seconds)
      OutboxRelay.drain
      assert_equal [ 2, 2.minutes.from_now ], event.reload.values_at(:relay_attempts, :next_attempt_at)
    end
  end

  test "a full sweep of failing events does not keep a newer event from being relayed" do
    failing_task = create(:board_task, board: @board, board_column: @column)
    failing = create_list(:trigger_event, OutboxRelay::DEFAULT_LIMIT,
      event_type: TriggerEngine::COLUMN_EVENT_TYPE, source: "column_workflow_binding:1",
      data: { "workflow_id" => @workflow.id }, project: @project, board_task: failing_task, actor: @user,
      relay_state: "pending", created_at: 10.minutes.ago)
    newer = pending_column_event(created_at: 5.minutes.ago)
    enqueue = lambda do |task:, **|
      raise StandardError, "queue down" if task == failing_task

      build(:workflow_run)
    end

    WorkflowService.stub(:enqueue, enqueue) do
      assert_equal 0, OutboxRelay.drain[:dispatched]
      travel(1.minute) { OutboxRelay.drain }
    end

    assert_equal "dispatched", newer.reload.relay_state
    assert(failing.all? { |event| event.reload.relay_attempts.between?(1, 2) })
  end
end
