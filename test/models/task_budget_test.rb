# frozen_string_literal: true

require "test_helper"

class TaskBudgetTest < ActiveSupport::TestCase
  include TaskBudgetsTestHelper

  setup { setup_budget_task }

  test "a limit must be positive" do
    row = build(:task_budget, board_task: @task, time_budget: 0)

    assert_not row.valid?
    assert_includes row.errors[:time_budget], "must be greater than 0"
  end

  test "no limit for this task excludes a limit of its own" do
    row = build(:task_budget, board_task: @task, cost_budget: 500, cost_unlimited: true)

    assert_not row.valid?
  end

  test "the whole-task row is unique per task" do
    create(:task_budget, board_task: @task)

    assert_raises(ActiveRecord::RecordNotUnique) { TaskBudget.new(board_task: @task).save!(validate: false) }
    assert_not build(:task_budget, board_task: @task).valid?
  end

  test "a workflow row is unique per task and workflow" do
    create(:task_budget, board_task: @task, workflow: @workflow)

    assert_not build(:task_budget, board_task: @task, workflow: @workflow).valid?
    assert build(:task_budget, board_task: @task).valid?
  end

  test "the workflow must belong to the project" do
    foreign = create(:workflow, scope: create(:project, company: @project.company, owner: @user))

    assert_not build(:task_budget, board_task: @task, workflow: foreign).valid?
  end

  test "a limit-only update runs no ownership query, and a foreign workflow is still refused" do
    row = TaskBudget.find(create(:task_budget, board_task: @task, workflow: @workflow).id)

    assert_no_queries_match(/FROM "workflows"/) { row.update!(time_budget: 60) }

    foreign = create(:workflow, scope: create(:project, company: @project.company, owner: @user))
    row.workflow_id = foreign.id
    assert_not row.valid?
  end
end

class TaskBudgetDefaultTest < ActiveSupport::TestCase
  include TaskBudgetsTestHelper

  setup { setup_budget_task }

  test "a limit must be positive or null" do
    assert build(:task_budget_default, project: @project, time_budget: nil).valid?
    assert_not build(:task_budget_default, project: @project, runs_budget: -1).valid?
  end

  test "the whole-task default is unique per project" do
    create(:task_budget_default, project: @project)

    assert_not build(:task_budget_default, project: @project).valid?
    assert_raises(ActiveRecord::RecordNotUnique) { TaskBudgetDefault.new(project: @project).save!(validate: false) }
  end

  test "a limit-only update runs no ownership query, and a foreign workflow is still refused" do
    row = TaskBudgetDefault.find(create(:task_budget_default, project: @project, workflow: @workflow).id)

    assert_no_queries_match(/FROM "workflows"/) { row.update!(time_budget: 60) }

    foreign = create(:workflow, scope: create(:project, company: @project.company, owner: @user))
    row.workflow_id = foreign.id
    assert_not row.valid?
  end
end
