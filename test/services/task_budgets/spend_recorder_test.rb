# frozen_string_literal: true

require "test_helper"

class TaskBudgets::SpendRecorderTest < ActiveSupport::TestCase
  include TaskBudgetsTestHelper

  setup { setup_budget_task }

  test "stores each measure of the ended runs for the whole task and the workflow" do
    other = create(:workflow, scope: @project)
    budget_run(seconds: 600, cost_cents: 150, tokens: 1000)
    budget_run(state: "failed", seconds: 60, cost_cents: 50, tokens: 500)
    budget_run(workflow: other, seconds: 30, cost_cents: 10, tokens: 5)

    TaskBudgets::SpendRecorder.record!(@task, workflow_id: @workflow.id)

    whole = @task.task_budgets.find_by!(workflow_id: nil)
    assert_equal [ 690, 210, 1505, 3 ], [ whole.time_spend, whole.cost_spend, whole.tokens_spend, whole.runs_spend ]
    row = @task.task_budgets.find_by!(workflow_id: @workflow.id)
    assert_equal [ 660, 200, 1500, 2 ], [ row.time_spend, row.cost_spend, row.tokens_spend, row.runs_spend ]
    assert_nil @task.task_budgets.find_by(workflow_id: other.id)
  end

  test "a run that has not ended adds nothing to the stored rows, runs included" do
    budget_run(seconds: 60, cost_cents: 10)
    budget_run(state: "running", seconds: 600, cost_cents: 500)
    budget_run(state: "pending")

    TaskBudgets::SpendRecorder.record!(@task, workflow_id: @workflow.id)

    row = @task.task_budgets.find_by!(workflow_id: nil)
    assert_equal [ 1, 10 ], [ row.runs_spend, row.cost_spend ]
  end

  test "a session counts once and a run without tokens adds none" do
    run = budget_run(seconds: 10, cost_cents: 100)
    create(:step_run, workflow_run: run, step: create(:step, workflow: @workflow),
                      terminal_session: run.step_runs.first.terminal_session)

    TaskBudgets::SpendRecorder.record!(@task, workflow_id: @workflow.id)

    row = @task.task_budgets.find_by!(workflow_id: nil)
    assert_equal [ 100, 0 ], [ row.cost_spend, row.tokens_spend ]
  end

  test "a run that never left the admission queue spends no time" do
    budget_run(execution_started_at: nil, completed_at: Time.current)

    TaskBudgets::SpendRecorder.record!(@task, workflow_id: @workflow.id)

    assert_equal [ 0, 1 ], @task.task_budgets.find_by!(workflow_id: nil).then { |r| [ r.time_spend, r.runs_spend ] }
  end

  test "recording again changes nothing and keeps the limits" do
    create(:task_budget, board_task: @task, time_budget: 1800)
    budget_run(seconds: 60, cost_cents: 5)

    2.times { TaskBudgets::SpendRecorder.record!(@task, workflow_id: @workflow.id) }

    assert_equal 2, @task.task_budgets.count
    row = @task.task_budgets.find_by!(workflow_id: nil)
    assert_equal [ 1800, 60, 1 ], [ row.time_budget, row.time_spend, row.runs_spend ]
  end

  test "a task with no budgets still gets rows" do
    budget_run(seconds: 5)

    assert_difference -> { TaskBudget.count }, 2 do
      TaskBudgets::SpendRecorder.record!(@task, workflow_id: @workflow.id)
    end
  end

  test "usage reported after the run ended is picked up by the next recording" do
    run = budget_run(seconds: 5, cost_cents: 0)
    TaskBudgets::SpendRecorder.record!(@task, workflow_id: @workflow.id)
    run.step_runs.first.terminal_session.usage_statistic.update!(cost_cents: 70)

    TaskBudgets::SpendRecorder.record!(@task, workflow_id: @workflow.id)

    assert_equal 70, @task.task_budgets.find_by!(workflow_id: nil).cost_spend
  end

  test "asks for a refresh of the task once the spend is written" do
    @task.expects(:touch)

    TaskBudgets::SpendRecorder.record!(@task, workflow_id: @workflow.id)
  end

  test "recording for a run covers its task and its workflow" do
    run = budget_run(seconds: 30)

    TaskBudgets::SpendRecorder.record_run!(run)

    assert_equal [ 30, 1 ], @task.task_budgets.find_by!(workflow_id: @workflow.id).then { |r| [ r.time_spend, r.runs_spend ] }
  end

  test "a run with no task records nothing" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)

    assert_no_difference -> { TaskBudget.count } do
      TaskBudgets::SpendRecorder.record_run!(run)
    end
  end
end
