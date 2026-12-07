# frozen_string_literal: true

require "test_helper"

class TaskBudgets::StatusTest < ActiveSupport::TestCase
  include TaskBudgetsTestHelper

  setup { setup_budget_task }

  def entries = TaskBudgets::Status.for(@task).index_by { |e| [ e.workflow_id, e.measure ] }

  test "a default is inherited with no spend until a row exists" do
    create(:task_budget_default, project: @project, time_budget: 3600)

    entry = entries.fetch([ nil, :time ])
    assert_equal [ :inherited, 3600, 0 ], [ entry.source, entry.limit, entry.spent ]
  end

  test "a task's value overrides a default, or is its own when there is no default" do
    create(:task_budget_default, project: @project, time_budget: 3600)
    create(:task_budget, board_task: @task, time_budget: 60, cost_budget: 500)

    assert_equal [ :overridden, 60 ], entries.fetch([ nil, :time ]).then { |e| [ e.source, e.limit ] }
    assert_equal [ :own, 500 ], entries.fetch([ nil, :cost ]).then { |e| [ e.source, e.limit ] }
  end

  test "no limit for this task is an entry without a limit" do
    create(:task_budget_default, project: @project, runs_budget: 3)
    create(:task_budget, board_task: @task, runs_unlimited: true)

    entry = entries.fetch([ nil, :runs ])
    assert_equal :unlimited, entry.source
    assert_not entry.limited?
  end

  test "a default changed after the task exists applies at once" do
    default = create(:task_budget_default, project: @project, runs_budget: 3)
    default.update!(runs_budget: 7)

    assert_equal 7, entries.fetch([ nil, :runs ]).limit
  end

  test "the spend is the task's stored row, and a workflow's entry carries its name" do
    create(:task_budget_default, project: @project, workflow: @workflow, runs_budget: 2)
    create(:task_budget, board_task: @task, workflow: @workflow, runs_spend: 2)

    entry = entries.fetch([ @workflow.id, :runs ])
    assert_predicate entry, :used_up?
    assert_equal "QA agent runs", entry.label
    assert_equal "2 runs of 2 runs", entry.amounts
  end

  test "preload answers a page in a fixed number of queries" do
    create(:task_budget_default, project: @project, runs_budget: 2)
    tasks = Array.new(3) { create(:board_task, board: @board, board_column: @task.board_column) }

    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { TaskBudgets::Status.preload(tasks) }

    assert_operator queries.size, :<=, 4
    assert(tasks.all? { |t| t.budget_entries.size == 1 })
  end

  test "the card status names the entry nearest its limit and the used-up one" do
    create(:task_budget, board_task: @task, time_budget: 100, time_spend: 10, runs_budget: 2, runs_spend: 2)

    status = @task.budget_status

    assert_equal "Total runs", status[:nearest][:label]
    assert_equal "Total runs", status[:used_up][:label]
    assert_equal 2, status[:entries].size
  end

  test "a task with no effective limit has no card status" do
    assert_nil @task.budget_status
  end
end
