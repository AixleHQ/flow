# frozen_string_literal: true

require "test_helper"

class WorkflowRunBudgetTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include TaskBudgetsTestHelper

  setup { setup_budget_task }

  test "a run reaching a terminal state enqueues the spend job" do
    run = budget_run(state: "running", seconds: 5)

    assert_enqueued_with(job: TaskBudgets::RecordSpendJob, args: [ @task.id, @workflow.id ]) { run.update!(state: "completed") }
  end

  test "a run starting, or a run with no task, enqueues nothing" do
    run = budget_run(state: "pending")
    assert_no_enqueued_jobs(only: TaskBudgets::RecordSpendJob) { run.update!(state: "running") }

    taskless = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    assert_no_enqueued_jobs(only: TaskBudgets::RecordSpendJob) { taskless.update!(state: "completed") }
  end

  test "the job records the spend" do
    budget_run(seconds: 5, cost_cents: 9)

    TaskBudgets::RecordSpendJob.perform_now(@task.id, @workflow.id)

    assert_equal 9, @task.task_budgets.find_by!(workflow_id: nil).cost_spend
  end

  test "the job ignores a task that is gone" do
    assert_nothing_raised { TaskBudgets::RecordSpendJob.perform_now(0, @workflow.id) }
  end
end
