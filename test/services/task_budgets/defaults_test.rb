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
end
