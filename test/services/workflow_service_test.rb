# frozen_string_literal: true

require "test_helper"

class WorkflowServiceTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    @workflow = create(:workflow, scope: @project)
    @step1 = create(:step, workflow: @workflow, position: 1, name: "Step 1")
    @step2 = create(:step, workflow: @workflow, position: 2, name: "Step 2")
    @credential = create(:agent_credential, user: @user, company: @company)
  end

  # == start ==

  test "start refuses a run whose owner has no agent credential in this company" do
    @credential.destroy!
    create(:agent_credential, user: @user, company: create(:company_membership, user: @user).company)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).never

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    assert_not run.persisted?
    assert_equal [ "No agent credentials. Connect an agent in Profile settings to run workflows." ],
                 run.errors.full_messages
    assert_equal 0, WorkflowRun.count
  end

  test "start creates workflow run with step runs and starts temporal" do
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = WorkflowService.start(
      workflow: @workflow,
      project: @project,
      user: @user, source: :web
    )

    assert run.persisted?
    assert_equal @workflow.id, run.workflow_id
    assert_equal @project.id, run.project_id
    assert_equal @user.id, run.user_id
    assert_equal "web", run.source
    assert_equal 2, run.step_runs.count
  end

  test "a run's step runs are created pending, in step order, at a cost that does not grow with the steps" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    @step2.update!(position: 0)
    queries = lambda do
      count = 0
      counter = lambda do |*, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]

        count += 1 if payload[:sql].match?(/step_runs/)
      end
      run = ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
      end
      [ run, count ]
    end

    run, two_steps = queries.call

    assert_equal [ @step2, @step1 ], run.step_runs.order(:id).map(&:step)
    assert_equal %w[pending pending], run.step_runs.map(&:state)
    assert_equal 2, run.step_runs_count
    assert_equal 2, run.reload.step_runs_count

    (3..5).each { |position| create(:step, workflow: @workflow, position: position) }
    assert_equal two_steps, queries.call.last
  end

  test "start persists agent_runtime when provided" do
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = WorkflowService.start(
      workflow: @workflow,
      project: @project,
      user: @user, source: :web,
      agent_runtime: "claude_code"
    )

    assert run.persisted?
    assert_equal "claude_code", run.agent_runtime
  end

  test "start with task associates board_task" do
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    task = create(:board_task, board: board, board_column: column)

    run = WorkflowService.start(
      workflow: @workflow,
      project: @project,
      user: @user, source: :web,
      task: task
    )

    assert run.persisted?
    assert_equal task.id, run.board_task_id
  end

  test "start validates non_interactive mode against step compatibility" do
    @step1.update!(allow_non_interactive: false)

    run = WorkflowService.start(
      workflow: @workflow,
      project: @project,
      user: @user, source: :web,
      mode: :non_interactive
    )

    assert run.errors[:mode].any?
    assert_not run.persisted?
  end

  test "start refuses an override that runs a step requiring input automatically, in any mode" do
    @step2.update!(allow_non_interactive: true)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).never

    runs = %i[mixed non_interactive].map do |mode|
      WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, mode: mode,
                            overrides: { @step1.id.to_s => { "auto_run" => true } })
    end

    runs.each do |run|
      assert_not run.persisted?
      assert_equal [ "Cannot run automatically: steps Step 1 require user interaction" ], run.errors.full_messages
    end
  end

  test "start lets an override hold a step that may run automatically for input" do
    @step1.update!(allow_non_interactive: true)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, mode: :mixed,
                                overrides: { @step1.id.to_s => { "auto_run" => false }, @step2.id.to_s => { "auto_run" => false } })

    assert run.persisted?
  end

  test "start refuses a run that would fail on a reference, and names it" do
    asset = create(:asset, scope: @project, created_by: @user, name: "brief.md")
    @step2.update!(instructions: "Read {{asset:#{asset.id}}}.")

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    assert_not run.persisted?
    assert_match(/This workflow would fail: "Step 2" references brief\.md, which is not attached to it\./,
                 run.errors.full_messages.to_sentence)
  end

  test "start counts the files picked for the run when a first step needs one" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    @step1.update!(input_asset_specs: [ { "name" => "brief.md" } ])
    brief = create(:asset, scope: @project, created_by: @user, name: "brief.md")

    refused = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    started = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, input_asset_ids: [ brief.id ])

    assert_not refused.persisted?
    assert_includes refused.errors.full_messages.to_sentence, "requires brief.md"
    assert started.persisted?
  end

  test "a data-flow check that crashes does not stop a run" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    DataFlow::Check.stubs(:for_workflow).raises(StandardError, "boom")

    assert WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web).persisted?
  end

  # == cancel ==

  test "cancel sends signal and cancels active step runs" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?

    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", "workflow_cancelled", nil).once

    WorkflowService.cancel(run: run)

    run.reload
    assert_equal "cancelled", run.state
  end

  # The cancellation itself is not the news — the reason is. A session killed by a
  # spend limit or a lost node has one, and the step is where a user sees it.
  test "cancel carries the session's diagnosed reason onto the step run" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:send_signal)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    step_run = run.step_runs.first
    session = create(:terminal_session, user: @user, project: @project,
                                        error_message: "You've hit your individual spend limit")
    step_run.update!(terminal_session: session)
    step_run.mark_running!
    Sessions::Lifecycle.stubs(:cancel)

    WorkflowService.cancel(run: run)

    assert_equal "You've hit your individual spend limit", step_run.reload.error_message
  end

  test "cancel leaves the step run unexplained when the generic reason is all there is" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:send_signal)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    step_run = run.step_runs.first
    session = create(:terminal_session, user: @user, project: @project, error_message: "Workflow cancelled")
    step_run.update!(terminal_session: session)
    step_run.mark_running!
    Sessions::Lifecycle.stubs(:cancel)

    WorkflowService.cancel(run: run)

    assert_predicate step_run.reload.error_message.to_s, :empty?
  end

  test "cancel records a workflow_cancelled activity in the task's project" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:send_signal)
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    task = create(:board_task, board: board, board_column: column)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, task: task)

    assert_difference("BoardActivity.count", 1) do
      WorkflowService.cancel(run: run)
    end

    activity = BoardActivity.by_event_type(:workflow_cancelled).sole
    assert_equal [ task.id, @project.id ], [ activity.board_task_id, activity.project_id ]
    assert_equal run.id, activity.metadata["workflow_run_id"]
  end

  test "cancel of a run that has already completed records nothing and tells no one" do
    TemporalService.stubs(:send_signal).returns(ok: true)
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user, board_task: task)
    stale = WorkflowRun.find(run.id)
    run.complete!
    other_user = create(:user, company: @company)

    assert_no_difference("BoardActivity.count") do
      assert_no_enqueued_jobs(only: Notifications::FanOutJob) { WorkflowService.cancel(run: stale, by: other_user) }
    end

    assert_equal "completed", run.reload.state
  end

  test "complete of a run a cancel already ended records nothing" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user, board_task: task)
    stale = WorkflowRun.find(run.id)
    WorkflowRun.find(run.id).cancel!

    assert_no_difference("BoardActivity.where(event_type: :workflow_completed).count") do
      WorkflowService.complete(run: stale)
    end

    assert_equal "cancelled", run.reload.state
  end

  test "fail of a run a cancel already ended leaves no reason and fails no step" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user, board_task: task)
    step_run = create(:step_run, :running, workflow_run: run, step: @step1)
    stale = WorkflowRun.find(run.id)
    WorkflowRun.find(run.id).cancel!

    assert_no_difference("BoardActivity.where(event_type: :workflow_failed).count") do
      WorkflowService.fail(run: stale, reason: "step_failed")
    end

    run.reload
    assert_equal "cancelled", run.state
    assert_nil run.failure_reason
    assert_equal "running", step_run.reload.state
  end

  test "fail finishes stopping the steps of a run that has already failed" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user, board_task: task)
    step_run = create(:step_run, :running, workflow_run: run, step: @step1)

    assert_no_difference("BoardActivity.where(event_type: :workflow_failed).count") do
      WorkflowService.fail(run: run)
    end

    assert_equal "failed", step_run.reload.state
  end

  test "fail ends a run that never got to start, with its steps and a record on the task" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: task)
    step_run = create(:step_run, workflow_run: run, step: @step1)

    assert_difference("BoardActivity.where(event_type: :workflow_failed).count", 1) do
      WorkflowService.fail(run: run, reason: "step_failed")
    end

    assert_equal %w[failed step_failed], [ run.reload.state, run.failure_reason ]
    assert_equal "cancelled", step_run.reload.state
  end

  test "fail records the reason on the run it fails" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)

    WorkflowService.fail(run: run, reason: "step_failed")

    run.reload
    assert_equal "failed", run.state
    assert_equal "step_failed", run.failure_reason
  end

  # == task budgets ==

  def budget_task
    board = create(:board, project: @project)
    create(:board_task, board: board, board_column: create(:board_column, board: board))
  end

  def finished_run_of(task)
    create(:workflow_run, :completed, workflow: @workflow, project: @project, user: @user, board_task: task)
  end

  test "a used-up task budget refuses the run and creates nothing" do
    task = budget_task
    create(:task_budget, board_task: task, runs_budget: 1)
    finished_run_of(task)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).never

    run = with_feature(:task_budgets, true, company: @company) do
      WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, task: task)
    end

    assert_not run.persisted?
    assert_equal [ "Task budget used up: Total runs. #{@workflow.name} did not start." ], run.errors.full_messages
    assert_equal 1, WorkflowRun.count
  end

  test "a run in progress counts against the budget when the next run is checked" do
    task = budget_task
    create(:task_budget, board_task: task, runs_budget: 1)
    create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user, board_task: task)

    run = with_feature(:task_budgets, true, company: @company) do
      WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web, task: task)
    end

    assert_not run.persisted?
  end

  test "the budget is not enforced with the flag off" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    task = budget_task
    create(:task_budget, board_task: task, runs_budget: 1)
    finished_run_of(task)

    run = with_feature(:task_budgets, false, company: @company) do
      WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, task: task)
    end

    assert run.persisted?
  end

  test "a run with no task is not checked" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    run = with_feature(:task_budgets, true, company: @company) do
      WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    end

    assert run.persisted?
  end

  test "a raised limit lets the next launch start" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    task = budget_task
    budget = create(:task_budget, board_task: task, runs_budget: 1)
    finished_run_of(task)
    budget.update!(runs_budget: 2)

    run = with_feature(:task_budgets, true, company: @company) do
      WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web, task: task)
    end

    assert run.persisted?
  end

  # A run fails when its Temporal execution crashes before the in-flight step
  # could mark itself. Without the fan-out the step stays "running" behind a
  # failed run, which get_workflow_run then shows as a live step on a dead run.
  test "fail marks the run's still-active step runs failed" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    step_run = run.step_runs.first
    step_run.mark_running!

    WorkflowService.fail(run: run)

    assert_equal "failed", run.reload.state
    assert_equal "failed", step_run.reload.state
    assert_equal "Run failed while this step was in flight", step_run.error_message
  end

  test "fail carries the session's diagnosed reason onto the orphaned step run" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    step_run = run.step_runs.first
    session = create(:terminal_session, :failed, user: @user, project: @project,
                                        error_message: "Session terminated: no output for 30 minutes.")
    step_run.update!(terminal_session: session)
    step_run.mark_running!

    WorkflowService.fail(run: run)

    assert_equal "failed", step_run.reload.state
    assert_equal "Session terminated: no output for 30 minutes.", step_run.error_message
  end

  test "fail cancels the steps the run never reached and fails only the one in flight" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    in_flight = run.step_runs.find_by!(step: @step1)
    in_flight.mark_running!
    not_reached = run.step_runs.find_by!(step: @step2)

    WorkflowService.fail(run: run)

    assert_equal "failed", in_flight.reload.state
    assert_equal StepRun::FAILED_IN_FLIGHT, in_flight.error_message
    assert_equal "cancelled", not_reached.reload.state
    assert_equal StepRun::NOT_REACHED, not_reached.error_message
    assert_equal in_flight, run.reload.failing_step_run
  end

  test "fail leaves an already-completed step run untouched" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    run.start! if run.may_start?
    step_run = run.step_runs.first
    step_run.mark_running!
    step_run.mark_completed!

    WorkflowService.fail(run: run)

    assert_equal "completed", step_run.reload.state
  end

  # == dispatch (transactional outbox) ==

  test "start marks the run dispatched once Temporal confirms the execution" do
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    assert_equal "dispatched", run.reload.relay_state
    assert_equal 1, run.relay_attempts
    assert_nil run.relay_error
  end

  # The failure this whole mechanism exists for: TemporalService.start_workflow
  # answers a failed RPC with { ok: false }, not an exception, so the old code
  # discarded it and reported a run that would never execute as started.
  # The run is committed and the relay WILL start it, so the caller is not told
  # it failed; the outage is reported instead of raised at them.
  test "start reports a refused start and leaves the run enrolled in the outbox" do
    TemporalService.stubs(:enabled?).returns(true)
    TemporalWorkflowRegistry.expects(:start_workflow_execution)
      .once.returns(ok: false, error: "storage is (re)initializing")
    Sentry.expects(:capture_exception).with { |e| e.is_a?(WorkflowService::DispatchFailed) && e.message.include?("storage is") }

    returned = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    run = WorkflowRun.sole
    assert_equal run, returned
    assert_equal "pending", run.relay_state
    assert_equal "pending", run.state
    assert_equal 1, run.relay_attempts
    assert_match(/storage is/, run.relay_error)
  end

  # A run that was never handed to Temporal is worth nothing without its steps
  # being re-drivable too, so the row has to survive the failed start.
  test "a run stranded by a failed dispatch keeps its step runs and becomes relay work" do
    TemporalService.stubs(:enabled?).returns(true)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: false, error: "unavailable")
    Sentry.stubs(:capture_exception)

    WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)

    run = WorkflowRun.sole
    assert_equal 2, run.step_runs.count
    assert_empty WorkflowRun.stuck_for_relay
    travel_to(WorkflowRun::RELAY_GRACE.from_now + 1.second) do
      assert_equal [ run.id ], WorkflowRun.stuck_for_relay.pluck(:id)
    end
  end

  # Development and test run with Temporal switched off. Nothing is stranded there
  # — there is no executor to strand it from, and no relay either, since the relay
  # is itself a Temporal schedule.
  test "dispatch! does not raise when the deployment has Temporal switched off" do
    TemporalService.stubs(:enabled?).returns(false)
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: false, error: "Temporal is disabled")

    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, relay_state: "pending")

    assert_nothing_raised { WorkflowService.dispatch!(run) }
    assert_equal "pending", run.reload.relay_state
  end

  test "dispatch! is safe to repeat and settles a run Temporal already had" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, relay_state: "pending")
    # A rejected duplicate is reported as success: the execution this run needs exists.
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true, workflow_id: "workflow-execution-#{run.id}")

    WorkflowService.dispatch!(run)

    assert_equal "dispatched", run.reload.relay_state
  end

  # == retry_step ==

  test "retry_step refuses a run that is still going" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, :failed, workflow_run: run, step: @step1)
    TemporalService.expects(:send_signal).never

    result = nil
    assert_no_difference([ "WorkflowRun.count", "StepRun.count" ]) do
      result = WorkflowService.retry_step(step_run: step_run)
    end

    assert_equal({ ok: false, error: "Only a failed run can be retried." }, result)
  end

  test "retry_step starts a new run reusing the failed run's params" do
    asset = create(:asset, scope: @project)
    repository = create(:repository, scope: @project, integration: create(:integration, company: @company))
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user,
      mode: "interactive", step_overrides: { @step1.id.to_s => { "auto_run" => false } },
      input_asset_ids: [ asset.id ], repository_ids: [ repository.id ], agent_runtime: "claude_code",
      shared_context: { "requested_model" => "opus" })
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed", error_message: "Some error")

    TemporalService.expects(:send_signal).never
    TemporalWorkflowRegistry.expects(:start_workflow_execution).once.returns(ok: true)

    result = nil
    assert_difference("WorkflowRun.count", 1) do
      result = WorkflowService.retry_step(step_run: step_run)
    end
    assert result[:ok]

    new_run = result[:run]
    assert new_run.persisted?
    assert_not_equal run.id, new_run.id
    assert_equal @workflow.id, new_run.workflow_id
    assert_equal "interactive", new_run.mode
    assert_equal({ @step1.id.to_s => { "auto_run" => false } }, new_run.step_overrides)
    assert_equal [ asset.id ], new_run.input_asset_ids
    assert_equal [ repository.id ], new_run.repository_ids
    assert_equal "claude_code", new_run.agent_runtime
    assert_equal "opus", new_run.shared_context["requested_model"]
    assert_equal "retry", new_run.source
    assert_equal run, new_run.retried_from_run

    # The old failed run is left exactly as it was.
    run.reload
    assert_equal "failed", run.state
    assert_equal "failed", step_run.reload.state
  end

  test "retry_step of a run on a retired runtime starts it on the owner's order, without the model picked for it" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user, agent_runtime: "gemini_cli",
                                         shared_context: { "requested_model" => "gemini-3-pro", "note" => "kept" })
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    new_run = WorkflowService.retry_step(step_run: step_run)[:run]

    assert_nil new_run.agent_runtime
    assert_equal({ "note" => "kept" }, new_run.shared_context.slice("requested_model", "note"))
    assert_equal "gemini_cli", run.reload.agent_runtime
  end

  test "retry_step reuses the original run's board_task on the new run" do
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    task = create(:board_task, board: board, board_column: column)
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user, board_task: task)
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")

    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    result = WorkflowService.retry_step(step_run: step_run)

    assert_equal task.id, result[:run].board_task_id
  end

  test "retry_step returns an error and creates no run when the new run fails validation" do
    # @step2 doesn't allow_non_interactive and has no override — replaying the
    # original run's non_interactive mode on a fresh start fails WorkflowService
    # .start's validate_mode! before anything is persisted or sent to Temporal.
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user, mode: "non_interactive")
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")

    TemporalWorkflowRegistry.expects(:start_workflow_execution).never

    result = nil
    assert_no_difference("WorkflowRun.count") do
      result = WorkflowService.retry_step(step_run: step_run)
    end
    refute(result[:ok])
  end

  test "retry_step refuses a cancelled run" do
    run = create(:workflow_run, :cancelled, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "failed")

    TemporalWorkflowRegistry.expects(:start_workflow_execution).never

    result = nil
    assert_no_difference("WorkflowRun.count") do
      result = WorkflowService.retry_step(step_run: step_run)
    end
    refute(result[:ok])
  end

  # == skip_step ==

  test "skip_step marks skipped and sends signal" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "running")

    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", "step_skipped", step_run.id).once

    WorkflowService.skip_step(step_run: step_run, reason: "Not needed")

    step_run.reload
    assert_equal "skipped", step_run.state
    assert_equal "Not needed", step_run.skip_reason
  end

  test "skip_step refuses a step that has already ended and signals nothing" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, :completed, workflow_run: run, step: @step1)
    TemporalService.expects(:send_signal).never

    result = WorkflowService.skip_step(step_run: step_run, reason: "Not needed")

    assert_equal({ ok: false, error: "This step has already ended." }, result)
    assert_equal "completed", step_run.reload.state
  end

  test "skip_step refuses a failed step, so its run can still be retried" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, :failed, workflow_run: run, step: @step1)
    TemporalService.expects(:send_signal).never

    result = WorkflowService.skip_step(step_run: step_run, reason: "Not needed")

    assert_equal({ ok: false, error: "This step has already ended." }, result)
    assert_equal "failed", step_run.reload.state
    assert step_run.retryable?
  end

  test "skip_step stops the session of the step it skips" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    session = create(:terminal_session, user: @user, project: @project, session_type: "workflow_step")
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "running", terminal_session: session)
    admission = SessionAdmissionService.enqueue!(session)
    SessionAdmissionService.drain!
    admission.reload.update!(launch_state: "claimed", claimed_at: Time.current)
    TemporalService.stubs(:send_signal).returns(ok: true)
    TemporalService.expects(:cancel_workflow).with(session.workflow_id).once.returns(ok: true)

    result = WorkflowService.skip_step(step_run: step_run, reason: "Not needed")

    assert_equal({ ok: true }, result)
    assert_equal "skipped", step_run.reload.state
    assert_equal "cancelled", session.reload.state
    assert_equal "running", run.reload.state
  end

  test "skip_step skips the step when its session can't be stopped" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    session = create(:terminal_session, user: @user, project: @project, session_type: "workflow_step", state: "ready")
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "running", terminal_session: session)
    TemporalService.stubs(:send_signal).returns(ok: true)
    Sessions::Lifecycle.expects(:cancel).once.raises(StandardError, "down")

    result = WorkflowService.skip_step(step_run: step_run, reason: "Not needed")

    assert_equal({ ok: true }, result)
    assert_equal "skipped", step_run.reload.state
  end

  test "skip_step leaves a suspended session to its own cleanup" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    session = create(:terminal_session, user: @user, project: @project, session_type: "workflow_step",
                                        state: "suspended")
    step_run = create(:step_run, workflow_run: run, step: @step1, state: "suspended", terminal_session: session)
    TemporalService.stubs(:send_signal).returns(ok: true)

    WorkflowService.skip_step(step_run: step_run, reason: "Not needed")

    assert_equal "skipped", step_run.reload.state
    assert_equal "suspended", session.reload.state
  end

  test "skip_step resumes a run paused for the skipped step's login" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    session, step_run = running_step_with_session(run, @step1)
    Sessions::AuthPause.new(session).pause!("Login expired")
    assert_equal "paused", run.reload.state
    TemporalService.stubs(:send_signal).returns(ok: true)

    WorkflowService.skip_step(step_run: step_run, reason: "Not needed")

    assert_equal "running", run.reload.state
    assert_equal "cancelled", session.reload.state
  end

  test "skip_step keeps the run paused while another step waits for a login" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    paused = [ @step1, @step2 ].map { |step| running_step_with_session(run, step) }
    paused.each { |session, _| Sessions::AuthPause.new(session).pause!("Login expired") }
    TemporalService.stubs(:send_signal).returns(ok: true)

    WorkflowService.skip_step(step_run: paused.first.last, reason: "Not needed")

    assert_equal "paused", run.reload.state
  end

  # == notify_container_finished ==

  test "notify_container_finished sends signal to workflow execution" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1)

    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", :container_finished, step_run.id)
                   .once.returns(ok: true)

    WorkflowService.notify_container_finished(step_run: step_run)
  end

  test "a container_finished signal an open run never got is reported" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1)
    TemporalService.stubs(:send_signal).returns(ok: false, error: "unavailable")
    TemporalService.stubs(:execution_state).with("workflow-execution-#{run.id}").returns(:running)
    Sentry.expects(:capture_exception).with { |e| e.is_a?(WorkflowService::SignalLost) && e.message.include?("step_run ##{step_run.id}") }

    WorkflowService.notify_container_finished(step_run: step_run)
  end

  test "a container_finished signal to a run that has already ended is not reported" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: @step1)
    TemporalService.stubs(:send_signal).returns(ok: false, error: "workflow execution already completed")
    TemporalService.stubs(:execution_state).returns(:closed)
    Sentry.expects(:capture_exception).never

    WorkflowService.notify_container_finished(step_run: step_run)
  end

  private

  def running_step_with_session(run, step)
    session = create(:terminal_session, user: @user, project: @project, session_type: "workflow_step", state: "ready")
    [ session, create(:step_run, workflow_run: run, step: step, state: "running", terminal_session: session) ]
  end
end
