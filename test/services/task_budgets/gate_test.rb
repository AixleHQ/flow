# frozen_string_literal: true

require "test_helper"

class TaskBudgets::GateTest < ActiveSupport::TestCase
  include TaskBudgetsTestHelper

  setup do
    setup_budget_task
    @next_workflow = create(:workflow, scope: @project, name: "Review agent")
  end

  def stop = TaskBudgets::Gate.stop_for(task: @task, workflow: @next_workflow)

  test "a running run of the previous column pushes the task over its limit, so the next run is refused" do
    create(:task_budget, board_task: @task, time_budget: 600)
    budget_run(state: "running", seconds: 900)

    result = stop

    assert_equal [ "Total", :time ], [ result.scope_name, result.measure ]
    assert_equal "Task budget used up: Total time, 15 min of 10 min. Review agent did not start.", result.message
  end

  test "the same limit passes when that run is absent" do
    create(:task_budget, board_task: @task, time_budget: 600)

    assert_nil stop
  end

  test "usage so far of a running run counts" do
    create(:task_budget, board_task: @task, cost_budget: 100)
    budget_run(state: "running", cost_cents: 100)

    assert_equal [ "Total", :cost ], stop.then { |r| [ r.scope_name, r.measure ] }
  end

  test "a pending run counts as a run" do
    create(:task_budget, board_task: @task, runs_budget: 1)
    budget_run(state: "pending")

    assert_equal [ "Total", :runs ], stop.then { |r| [ r.scope_name, r.measure ] }
  end

  test "the stored rows are not read: a stored spend of zero does not let a run through" do
    create(:task_budget, board_task: @task, runs_budget: 1, runs_spend: 0)
    budget_run(state: "completed")

    assert stop
  end

  test "a workflow limit refuses only that workflow" do
    create(:task_budget, board_task: @task, workflow: @workflow, runs_budget: 1)
    budget_run(workflow: @workflow)

    assert_nil stop
    assert_equal [ "QA agent", :runs ],
                 TaskBudgets::Gate.stop_for(task: @task, workflow: @workflow).then { |r| [ r.scope_name, r.measure ] }
  end

  test "an inherited default is enforced and a task override replaces it" do
    create(:task_budget_default, project: @project, runs_budget: 1)
    budget_run

    assert stop

    create(:task_budget, board_task: @task, runs_budget: 5)
    assert_nil stop
  end

  test "no limit for this task switches an inherited default off" do
    create(:task_budget_default, project: @project, runs_budget: 1)
    create(:task_budget, board_task: @task, runs_unlimited: true)
    budget_run

    assert_nil stop
  end

  test "a raised limit lets the next launch pass" do
    row = create(:task_budget, board_task: @task, runs_budget: 1)
    budget_run
    assert stop

    row.update!(runs_budget: 2)

    assert_nil stop
  end

  test "without any limit no spend is computed" do
    budget_run

    WorkflowRun.expects(:budget_spend_by_workflow_live).never
    assert_nil stop
  end

  # The same cases the card runs on the frontend (app/frontend/pages/Projects/Board/budgetEntries.test.ts).
  JSON.parse(Rails.root.join("app/frontend/test/taskBudgetCases.json").read).each do |example|
    test "effective limit: #{example['name']}" do
      task_row = example["task"] && TaskBudget.new(example["task"].except("spent"))
      default_row = example["default"] && TaskBudgetDefault.new(example["default"])

      limit = TaskBudgets::Gate.effective_limit(task_row, default_row, :time)
      example["limit"].nil? ? assert_nil(limit) : assert_equal(example["limit"], limit)
    end
  end
end
