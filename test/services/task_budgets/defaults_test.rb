# frozen_string_literal: true

require "test_helper"

class TaskBudgets::DefaultsTest < ActiveSupport::TestCase
  include TaskBudgetsTestHelper

  setup { setup_budget_task }

  test "writes the default of the whole task and of a workflow" do
    TaskBudgets::Defaults.replace!(project: @project, workflow: nil, fields: { time_budget: 600, runs_budget: 3 })
    TaskBudgets::Defaults.replace!(project: @project, workflow: @workflow, fields: { time_budget: 60 })

    assert_equal [ 600, 3 ], @project.task_budget_defaults.find_by!(workflow_id: nil).then { |r| [ r.time_budget, r.runs_budget ] }
    assert_equal 60, @project.task_budget_defaults.find_by!(workflow_id: @workflow.id).time_budget
  end

  test "a nil limit takes the default away, and a row with no limit left is deleted" do
    TaskBudgets::Defaults.replace!(project: @project, workflow: nil, fields: { time_budget: 600, runs_budget: 2 })
    TaskBudgets::Defaults.replace!(project: @project, workflow: nil, fields: { time_budget: nil })
    assert_equal [ nil, 2 ], @project.task_budget_defaults.find_by!(workflow_id: nil).then { |r| [ r.time_budget, r.runs_budget ] }

    TaskBudgets::Defaults.replace!(project: @project, workflow: nil, fields: { runs_budget: nil })
    assert_equal 0, @project.task_budget_defaults.count
  end

  test "refuses a value that is not a whole number, or not positive" do
    assert_raises(TaskBudgets::Invalid) { TaskBudgets::Defaults.replace!(project: @project, workflow: nil, fields: { time_budget: "10" }) }
    assert_raises(TaskBudgets::Invalid) { TaskBudgets::Defaults.replace!(project: @project, workflow: nil, fields: { time_budget: -5 }) }
  end

  test "refuses a field a default row does not have" do
    assert_raises(TaskBudgets::Invalid) { TaskBudgets::Defaults.replace!(project: @project, workflow: nil, fields: { time_unlimited: true }) }
  end

  test "a column's budget is written to the default of its workflow, and refused without one" do
    column = @task.board_column
    fields = { time_budget: 60 }

    assert_raises(TaskBudgets::Invalid) { TaskBudgets::Defaults.replace_for_column!(project: @project, column: column, fields: fields) }

    ColumnWorkflowBinding.create!(board_column: column, workflow: @workflow, trigger_mode: :manual, cooldown_seconds: 0)
    TaskBudgets::Defaults.replace_for_column!(project: @project, column: column, fields: fields)

    assert_equal 60, @project.task_budget_defaults.find_by!(workflow_id: @workflow.id).time_budget
  end

  test "a column's budget refuses a nested value" do
    assert_raises(TaskBudgets::Invalid) do
      TaskBudgets::Defaults.replace_for_column!(project: @project, column: @task.board_column, fields: { time_budget: { a: 1 } })
    end
  end

  test "writing a default asks the board to refresh" do
    BoardRefresh.expects(:request).with(@project.board).at_least_once

    TaskBudgets::Defaults.replace!(project: @project, workflow: nil, fields: { time_budget: 600 })
  end
end
