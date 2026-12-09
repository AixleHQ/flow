# frozen_string_literal: true

require "test_helper"

class TaskBudgets::OverridesTest < ActiveSupport::TestCase
  include TaskBudgetsTestHelper

  setup { setup_budget_task }

  def apply(fields, workflow_id: nil) = TaskBudgets::Overrides.apply!(task: @task, workflow_id: workflow_id, fields: fields)

  test "sets a limit of the task's own" do
    apply({ cost_budget: 500 })

    assert_equal 500, @task.task_budgets.find_by!(workflow_id: nil).cost_budget
  end

  test "writes the row of one workflow" do
    apply({ time_budget: 600 }, workflow_id: @workflow.id)

    assert_equal 600, @task.task_budgets.find_by!(workflow_id: @workflow.id).time_budget
  end

  test "switches a measure off for this task, and a nil limit takes the default again" do
    create(:task_budget_default, project: @project, time_budget: 3600)

    apply({ time_budget: nil, time_unlimited: true })
    assert_predicate @task.task_budgets.find_by!(workflow_id: nil), :time_unlimited

    apply({ time_unlimited: false })
    row = @task.task_budgets.find_by!(workflow_id: nil)
    assert_not row.time_unlimited
    assert_nil row.time_budget
  end

  test "refuses a limit together with no limit for the same measure" do
    assert_raises(TaskBudgets::Invalid) { apply({ time_budget: 60, time_unlimited: true }) }
  end

  test "refuses a limit that is not a whole positive number" do
    assert_raises(TaskBudgets::Invalid) { apply({ time_budget: "30" }) }
    assert_raises(TaskBudgets::Invalid) { apply({ time_budget: 0 }) }
    assert_raises(TaskBudgets::Invalid) { apply({ time_budget: { a: 1 } }) }
  end

  test "refuses a field the row does not have, and a flag that is not a boolean" do
    assert_raises(TaskBudgets::Invalid) { apply({ time_spend: 1 }) }
    assert_raises(TaskBudgets::Invalid) { apply({ time_unlimited: "yes" }) }
  end

  test "a nil limit on a task with no row creates no row" do
    apply({ time_budget: nil })

    assert_equal 0, @task.task_budgets.count
  end

  test "takes the task's advisory lock before it writes the first row" do
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }
    apply({ cost_budget: 500 })
    ActiveSupport::Notifications.unsubscribe(subscriber)

    lock = statements.index { |sql| sql.include?("pg_advisory_xact_lock") }
    insert = statements.index { |sql| sql.include?('INSERT INTO "task_budgets"') }
    assert lock, "no advisory lock was taken"
    assert_operator lock, :<, insert
  end

  test "asks for a refresh of the task after the change" do
    @task.expects(:touch)

    apply({ cost_budget: 500 })
  end

  test "a body with a key that is not a field is refused" do
    assert_raises(TaskBudgets::Invalid) { TaskBudgets::Overrides.apply_body!(task: @task, body: { time_spend: 5 }) }
    assert_equal 0, @task.task_budgets.count
  end

  test "a body names the workflow as a whole number or null" do
    TaskBudgets::Overrides.apply_body!(task: @task, body: { workflow_id: @workflow.id, time_budget: 600 })
    TaskBudgets::Overrides.apply_body!(task: @task, body: { workflow_id: nil, time_budget: 60 })

    assert_equal [ 600, 60 ], [ @workflow.id, nil ].map { |id| @task.task_budgets.find_by!(workflow_id: id).time_budget }
  end

  test "a workflow id that is not a whole number or null is refused, not coerced" do
    [ @workflow.id.to_s, 1.5, [ @workflow.id ], {}, "" ].each do |value|
      assert_raises(TaskBudgets::Invalid) { apply({ time_budget: 600 }, workflow_id: value) }
    end
    assert_equal 0, @task.task_budgets.count
  end
end
