# frozen_string_literal: true

require "test_helper"

# The card reads `state` off the runs in this payload, so what this resource
# says about a run is what the board tells a human at a glance.
class BoardTaskResourceTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @board = create(:board, project: @project)
    @column = create(:board_column, board: @board)
    @task = create(:board_task, board: @board, board_column: @column)
    @workflow = create(:workflow, scope: @project)
  end

  def run_with_session(state, run_state: :running)
    run = create(:workflow_run, run_state, workflow: @workflow, project: @project, user: @user, board_task: @task)
    step_run = create(:step_run, workflow_run: run)
    step_run.update!(terminal_session: create(:terminal_session, project: @project, user: @user,
                                              session_type: "workflow_step", state: state))
    run
  end

  test "a run waiting for a session slot is reported as queued, not running" do
    run = run_with_session("queued")

    states = BoardTaskResource.new(@task.reload).to_h["recentWorkflowRuns"].map { |r| r[:state] || r["state"] }

    assert_equal [ "queued" ], states,
      "the card would otherwise claim work is happening while it waits for capacity"
    assert_equal "running", run.reload.state, "the run's own state is untouched"
  end

  test "a run that is executing keeps its own state" do
    run_with_session("ready")

    states = BoardTaskResource.new(@task.reload).to_h["recentWorkflowRuns"].map { |r| r[:state] || r["state"] }

    assert_equal [ "running" ], states
  end

  test "a finished run tells the card how long it ran, leaving out its wait in the queue, and a failed one why" do
    done = create(:workflow_run, :completed, workflow: @workflow, project: @project, user: @user, board_task: @task,
                                             started_at: 10.minutes.ago, execution_started_at: 90.seconds.ago,
                                             completed_at: Time.current, created_at: 11.minutes.ago)
    failed = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user, board_task: @task,
                                            failure_reason: "unsatisfiable_dependencies")

    runs = BoardTaskResource.new(@task.reload).to_h["recentWorkflowRuns"].index_by { |r| r[:id] || r["id"] }

    assert_equal 90, runs[done.id]["durationSeconds"]
    assert_equal "Unsatisfiable dependencies", runs[failed.id]["errorMessage"]
  end

  # The board resolves this once for the whole page; a card handed the answer
  # must use it rather than asking again.
  test "a caller-supplied answer is used instead of querying per card" do
    run = run_with_session("ready")

    payload = BoardTaskResource.new(@task.reload, params: { waiting_runs: Set[run.id] }).to_h
    states = payload["recentWorkflowRuns"].map { |r| r[:state] || r["state"] }

    assert_equal [ "queued" ], states
  end

  test "a list caller's runs are the ones the card shows" do
    create(:workflow_run, :completed, workflow: @workflow, project: @project, user: @user, board_task: @task,
                                      created_at: 2.hours.ago)
    newer = create(:workflow_run, :completed, workflow: @workflow, project: @project, user: @user, board_task: @task,
                                              created_at: 1.hour.ago)
    recent = WorkflowRun.recent_by_task([ @task.id ], limit: 1)

    runs = BoardTaskResource.new(@task.reload, params: { recent_runs: recent, waiting_runs: Set.new }).to_h["recentWorkflowRuns"]

    assert_equal [ newer.id ], runs.map { |r| r[:id] || r["id"] }
  end

  test "a card can leave the description out while the task drawer keeps it" do
    @task.update!(description: "Steps to reproduce")

    assert_nil BoardTaskResource.new(@task, params: { without_description: true }).to_h["description"]
    assert_equal "Steps to reproduce", BoardTaskResource.new(@task).to_h["description"]
    assert_equal "Steps to reproduce",
                 TaskDetailResource.new(@task, params: { without_description: true }).to_h["description"]
  end

  test "a gate's route is named from the board's column names when the caller has them, else from the gate" do
    design = create(:board_column, board: @board, name: "Design")
    @task.gates.create!(gate_type: :review, creator: @user, on_pass_column: design)

    column_names = BoardTaskResource.route_column_names([ @task.reload ])
    with_names = BoardTaskResource.new(@task, params: { column_names: column_names }).to_h
    alone = BoardTaskResource.new(@task.reload).to_h

    [ with_names, alone ].each do |payload|
      gate = payload["pendingGates"].first.stringify_keys
      assert_equal [ "Design", nil ], gate.values_at("onPass", "onFail")
    end
  end

  test "naming routes costs no query while no gate is routed" do
    @task.gates.create!(gate_type: :review, creator: @user)
    tasks = BoardTask.where(id: @task.id).includes(:gates).to_a

    assert_no_queries { assert_equal({}, BoardTaskResource.route_column_names(tasks)) }
  end
end
