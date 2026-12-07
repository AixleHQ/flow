# frozen_string_literal: true

require "test_helper"

class TaskBudgets::DefaultsTest < ActiveSupport::TestCase
  include TaskBudgetsTestHelper

  setup { setup_budget_task }

  test "writes the default of the whole task and of a workflow" do
    TaskBudgets::Defaults.replace!(project: @project, workflow: nil, limits: { time: 600, cost: nil, tokens: nil, runs: 3 })
    TaskBudgets::Defaults.replace!(project: @project, workflow: @workflow, limits: { time: 60, cost: nil, tokens: nil, runs: nil })

    assert_equal [ 600, 3 ], @project.task_budget_defaults.find_by!(workflow_id: nil).then { |r| [ r.time_budget, r.runs_budget ] }
    assert_equal 60, @project.task_budget_defaults.find_by!(workflow_id: @workflow.id).time_budget
  end

  test "a row with no limit left is deleted" do
    TaskBudgets::Defaults.replace!(project: @project, workflow: nil, limits: { time: 600, cost: nil, tokens: nil, runs: nil })
    TaskBudgets::Defaults.replace!(project: @project, workflow: nil, limits: { time: nil, cost: nil, tokens: nil, runs: nil })

    assert_equal 0, @project.task_budget_defaults.count
  end

  test "refuses a value that is not a whole number, or not positive" do
    assert_raises(TaskBudgets::Invalid) do
      TaskBudgets::Defaults.replace!(project: @project, workflow: nil, limits: { time: "10", cost: nil, tokens: nil, runs: nil })
    end
    assert_raises(TaskBudgets::Invalid) do
      TaskBudgets::Defaults.replace!(project: @project, workflow: nil, limits: { time: -5, cost: nil, tokens: nil, runs: nil })
    end
  end

  test "a column's budget is written to the default of its workflow, and refused without one" do
    column = @task.board_column
    limits = { time: 60, cost: nil, tokens: nil, runs: nil }

    assert_raises(TaskBudgets::Invalid) { TaskBudgets::Defaults.replace_for_column!(project: @project, column: column, limits: limits) }

    ColumnWorkflowBinding.create!(board_column: column, workflow: @workflow, trigger_mode: :manual, cooldown_seconds: 0)
    TaskBudgets::Defaults.replace_for_column!(project: @project, column: column, limits: limits)

    assert_equal 60, TaskBudgets::Defaults.for_workflow(project: @project, workflow: @workflow).time_budget
  end

  test "a column's budget refuses a nested value" do
    assert_raises(TaskBudgets::Invalid) do
      TaskBudgets::Defaults.replace_for_column!(project: @project, column: @task.board_column, limits: { time: { a: 1 } })
    end
  end

  test "writing a default asks the board to refresh" do
    BoardRefresh.expects(:request).with(@project.board).at_least_once

    TaskBudgets::Defaults.replace!(project: @project, workflow: nil, limits: { time: 600, cost: nil, tokens: nil, runs: nil })
  end
end
