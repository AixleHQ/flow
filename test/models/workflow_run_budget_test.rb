# frozen_string_literal: true

require "test_helper"

class WorkflowRunBudgetTest < ActiveSupport::TestCase
  include TaskBudgetsTestHelper

  setup { setup_budget_task }

  %i[complete! fail! cancel!].each do |event|
    test "#{event} records the task's spend in the same transaction" do
      run = budget_run(state: "running", seconds: 5, cost_cents: 9)

      run.public_send(event)

      assert_equal [ 9, 1 ], @task.task_budgets.find_by!(workflow_id: nil).then { |row| [ row.cost_spend, row.runs_spend ] }
    end
  end

  test "failing a run before it started records its spend" do
    run = budget_run(state: "pending")

    run.fail_before_start!

    assert_equal 1, @task.task_budgets.find_by!(workflow_id: nil).runs_spend
  end

  test "a spend that cannot be written leaves the run in its state" do
    run = budget_run(state: "running", seconds: 5)
    TaskBudgets::SpendRecorder.stubs(:record_run!).raises(ActiveRecord::StatementInvalid)

    assert_raises(ActiveRecord::StatementInvalid) { run.complete! }

    assert_equal "running", run.reload.state
  end

  test "a run starting, or a run with no task, records nothing" do
    run = budget_run(state: "pending")
    assert_no_difference(-> { TaskBudget.count }) { run.start! }

    taskless = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    assert_no_difference(-> { TaskBudget.count }) { taskless.complete! }
  end
end
