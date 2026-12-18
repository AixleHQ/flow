# frozen_string_literal: true

require "test_helper"

class Boards::JourneyTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, name: "Ana Example")
    @project = create(:project, :standalone)
    @dev = create(:board, project: @project, name: "Dev", key: "DEV")
    @qa = create(:board, project: @project, name: "QA", key: "QA")
    @backlog = create(:board_column, board: @dev, name: "Backlog")
    @review = create(:board_column, board: @dev, name: "Code review")
    @testing = create(:board_column, board: @qa, name: "Testing")
    @task = create(:board_task, board_column: @backlog, created_at: 3.days.ago)
  end

  def transition(from, to, at:, **attrs)
    ColumnTransition.create!(board_task: @task, from_column: from, to_column: to, actor_type: :human, created_at: at, **attrs)
  end

  test "a task that never moved shows the column it was created in" do
    steps = Boards::Journey.for(@task)

    assert_equal 1, steps.size
    assert_equal({ id: @backlog.id, name: "Backlog", boards: [ { key: "DEV", name: "Dev" } ] }, steps.first[:column])
    assert steps.first[:created]
  end

  test "moves come newest first, across boards, with who made them and the run" do
    workflow = create(:workflow, scope: @project, name: "PR review")
    run = create(:workflow_run, workflow: workflow, project: @project)
    transition(@backlog, @review, at: 2.days.ago, actor: @user)
    transition(@review, @testing, at: 1.day.ago, actor_type: :agent, workflow_run: run)

    steps = Boards::Journey.for(@task)

    assert_equal [ "Testing", "Code review", "Backlog" ], steps.map { |s| s[:column][:name] }
    assert_equal [ [ { key: "QA", name: "QA" } ] ], [ steps.first[:column][:boards] ]
    assert_equal [ "agent", "PR review", { id: run.id, workflow_name: "PR review" } ],
                 steps.first.values_at(:actor_type, :actor_name, :workflow_run)
    assert_equal [ "human", "Ana Example" ], steps.second.values_at(:actor_type, :actor_name)
    assert_equal [ false, false, true ], steps.pluck(:created)
  end

  test "a step into a column deleted since has no column" do
    gone = create(:board_column, board: @dev, name: "Gone")
    transition(@backlog, gone, at: 2.days.ago)
    transition(gone, @review, at: 1.day.ago)
    @task.update_columns(board_column_id: @review.id)
    gone.destroy!

    steps = Boards::Journey.for(@task.reload)

    assert_equal [ "Code review", nil, "Backlog" ], steps.map { |s| s[:column]&.dig(:name) }
  end
end
