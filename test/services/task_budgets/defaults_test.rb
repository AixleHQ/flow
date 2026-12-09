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

  # The first write of a row: the writer found none, and another one inserted it before this
  # one did. The stale row's insert hits the unique index; the write looks the row up again.
  def race_on_first_write(workflow:, winner:)
    proxy = @project.task_budget_defaults
    stale = proxy.build(workflow_id: workflow&.id)
    stale.define_singleton_method(:save!) do |*|
      proxy.unstub(:find_or_initialize_by)
      raise ActiveRecord::RecordNotUnique
    end
    winner.call
    proxy.stubs(:find_or_initialize_by).returns(stale)

    TaskBudgets::Defaults.replace!(project: @project, workflow: workflow, fields: { time_budget: 600 })
  end

  test "two first writes of the whole-task default both apply" do
    race_on_first_write(workflow: nil, winner: -> { create(:task_budget_default, project: @project, runs_budget: 5) })

    row = @project.task_budget_defaults.find_by!(workflow_id: nil)
    assert_equal [ 600, 5 ], [ row.time_budget, row.runs_budget ]
    assert_equal 1, @project.task_budget_defaults.count
  end

  test "two first writes of a workflow default both apply" do
    race_on_first_write(workflow: @workflow, winner: -> { create(:task_budget_default, project: @project, workflow: @workflow, runs_budget: 5) })

    row = @project.task_budget_defaults.find_by!(workflow_id: @workflow.id)
    assert_equal [ 600, 5 ], [ row.time_budget, row.runs_budget ]
    assert_equal 1, @project.task_budget_defaults.count
  end

  test "a first write refused by the uniqueness validation is applied to the winner's row" do
    proxy = @project.task_budget_defaults
    stale = proxy.build(workflow_id: @workflow.id)
    stale.define_singleton_method(:save!) do |*|
      proxy.unstub(:find_or_initialize_by)
      errors.add(:workflow_id, :taken)
      raise ActiveRecord::RecordInvalid, self
    end
    create(:task_budget_default, project: @project, workflow: @workflow, runs_budget: 5)
    proxy.stubs(:find_or_initialize_by).returns(stale)

    TaskBudgets::Defaults.replace!(project: @project, workflow: @workflow, fields: { time_budget: 600 })

    row = @project.task_budget_defaults.find_by!(workflow_id: @workflow.id)
    assert_equal [ 600, 5 ], [ row.time_budget, row.runs_budget ]
  end

  test "a real unique violation inside the caller's transaction is retried" do
    proxy = @project.task_budget_defaults
    stale = proxy.build(workflow_id: @workflow.id)
    stale.define_singleton_method(:save!) do |*|
      proxy.unstub(:find_or_initialize_by)
      self.class.instance_method(:save!).bind(self).call(validate: false)
    end
    create(:task_budget_default, project: @project, workflow: @workflow, runs_budget: 5)
    proxy.stubs(:find_or_initialize_by).returns(stale)

    ActiveRecord::Base.transaction do
      TaskBudgets::Defaults.replace!(project: @project, workflow: @workflow, fields: { time_budget: 600 })
    end

    row = @project.task_budget_defaults.find_by!(workflow_id: @workflow.id)
    assert_equal [ 600, 5 ], [ row.time_budget, row.runs_budget ]
  end
end
