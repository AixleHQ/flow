# frozen_string_literal: true

require "test_helper"

class TaskBudgets::OverridesTest < ActiveSupport::TestCase
  include TaskBudgetsTestHelper

  setup { setup_budget_task }

  def apply(**args) = TaskBudgets::Overrides.apply!(task: @task, workflow_id: nil, **args)

  test "sets a limit of the task's own" do
    apply(measure: "cost", mode: "limit", limit_value: 500)

    assert_equal 500, @task.task_budgets.find_by!(workflow_id: nil).cost_budget
  end

  test "switches an inherited default off, and inherits again" do
    create(:task_budget_default, project: @project, time_budget: 3600)

    apply(measure: "time", mode: "unlimited")
    assert_predicate @task.task_budgets.find_by!(workflow_id: nil), :time_unlimited

    apply(measure: "time", mode: "inherit")
    row = @task.task_budgets.find_by!(workflow_id: nil)
    assert_not row.time_unlimited
    assert_nil row.time_budget
  end

  test "refuses no limit for a measure that has no default" do
    assert_raises(TaskBudgets::Invalid) { apply(measure: "time", mode: "unlimited") }
  end

  test "refuses a limit that is not a whole positive number" do
    assert_raises(TaskBudgets::Invalid) { apply(measure: "time", mode: "limit", limit_value: "30") }
    assert_raises(TaskBudgets::Invalid) { apply(measure: "time", mode: "limit", limit_value: 0) }
  end

  test "refuses an unknown measure or mode" do
    assert_raises(TaskBudgets::Invalid) { apply(measure: "memory", mode: "limit", limit_value: 1) }
    assert_raises(TaskBudgets::Invalid) { apply(measure: "time", mode: "stop") }
  end

  test "inheriting a measure that was never set creates no row" do
    apply(measure: "time", mode: "inherit")

    assert_equal 0, @task.task_budgets.count
  end

  test "takes the task's advisory lock before it writes the first row" do
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }
    apply(measure: "cost", mode: "limit", limit_value: 500)
    ActiveSupport::Notifications.unsubscribe(subscriber)

    lock = statements.index { |sql| sql.include?("pg_advisory_xact_lock") }
    insert = statements.index { |sql| sql.include?('INSERT INTO "task_budgets"') }
    assert lock, "no advisory lock was taken"
    assert_operator lock, :<, insert
  end

  test "asks for a refresh of the task after the change" do
    @task.expects(:touch)

    apply(measure: "cost", mode: "limit", limit_value: 500)
  end
end
