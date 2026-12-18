# frozen_string_literal: true

require "test_helper"

class Boards::MovesTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    board = create(:board, project: @project, name: "Dev", key: "DEV")
    @backlog = create(:board_column, board: board, name: "Backlog")
    @review = create(:board_column, board: board, name: "Code review")
    @qa = create(:board_column, project: @project, name: "Ready for QA")
    @person = create(:user, company: @project.company, name: "Dana Reviewer")
    @task = create(:board_task, board_column: @qa, title: "Fix the login form")
    @workflow = create(:workflow, scope: @project, name: "PR review")
    @run = create(:workflow_run, workflow: @workflow, project: @project, user: @person, board_task: @task)
  end

  test "observed moves are one arc per pair of columns and actor kind, a run's move naming its workflow" do
    2.times { move(@review, @qa, actor_type: :agent, workflow_run: @run) }
    move(@review, @qa, actor: @person)
    move(@backlog, @review, actor: @person)
    move(@qa, @review, actor_type: :gate)
    move(@qa, @backlog, actor_type: :auto_trigger)

    arcs = Boards::Moves.new(@project).observed.map do |arc|
      arc.values_at(:from_column_id, :to_column_id, :kind, :workflow_id, :workflow_name, :count)
    end

    assert_equal [
      [ @backlog.id, @review.id, "people", nil, nil, 1 ],
      [ @review.id, @qa.id, "people", nil, nil, 1 ],
      [ @review.id, @qa.id, "workflow", @workflow.id, "PR review", 2 ],
      [ @qa.id, @backlog.id, "automation", nil, nil, 1 ],
      [ @qa.id, @review.id, "automation", nil, nil, 1 ]
    ], arcs.sort_by { |arc| arc.first(3) }
  end

  test "the window is 7, 14 or 30 days, any other value reads as 14, and older moves are left out" do
    move(@backlog, @review, actor: @person, at: 3.days.ago)
    move(@backlog, @review, actor: @person, at: 10.days.ago)
    move(@backlog, @review, actor: @person, at: 20.days.ago)
    move(@backlog, @review, actor: @person, at: 40.days.ago)

    counts = [ 7, "30", 14, 3, "soon", nil ].map do |days|
      moves = Boards::Moves.new(@project, days: days)
      [ moves.days, moves.observed.sum { |arc| arc[:count] } ]
    end

    assert_equal [ [ 7, 1 ], [ 30, 3 ], [ 14, 2 ], [ 14, 2 ], [ 14, 2 ], [ 14, 2 ] ], counts
  end

  test "a move from or into a deleted column, or within one column, is left out" do
    move(nil, @review, actor: @person)
    move(@review, nil, actor: @person)
    move(@review, @review, actor: @person)
    move(@review, @qa, actor: @person)

    assert_equal [ [ @review.id, @qa.id ] ],
                 Boards::Moves.new(@project).observed.map { |arc| arc.values_at(:from_column_id, :to_column_id) }
  end

  test "an arc keeps its five newest moves, newest first, with the task and the actor" do
    others = create_list(:board_task, 6, board_column: @qa).each_with_index.map do |task, index|
      move(@review, @qa, actor: @person, task: task, at: (index + 1).hours.ago)
      task
    end

    arc = Boards::Moves.new(@project).observed.sole

    assert_equal 6, arc[:count]
    assert_equal others.first(5).map(&:number), arc[:recent].pluck(:number)
    assert_equal({ number: others.first.number, title: others.first.title, actor: "Dana Reviewer" },
                 arc[:recent].first.except(:at))
    assert_equal arc[:recent].pluck(:at).sort.reverse, arc[:recent].pluck(:at)
  end

  test "moves of another project are left out" do
    other = create(:project, :standalone)
    column = create(:board_column, project: other, name: "Elsewhere")
    task = create(:board_task, board_column: column)
    ColumnTransition.create!(board_task: task, from_column: column,
                             to_column: create(:board_column, project: other), actor_type: :gate)

    assert_empty Boards::Moves.new(@project).observed
  end

  test "planned moves are the routes of pending gates, counted per route and outcome" do
    second = create(:board_task, board_column: @qa)
    @task.gates.create!(gate_type: :review, creator: @person, on_pass_column: @review, on_fail_column: @backlog)
    second.gates.create!(gate_type: :review, creator: @person, on_pass_column: @review)
    second.gates.create!(gate_type: :review, creator: @person, on_pass_column: @qa)
    @task.gates.create!(gate_type: :review, creator: @person, on_pass_column: @backlog, status: "resolved")

    planned = Boards::Moves.new(@project).planned

    assert_equal [
      { from_column_id: @qa.id, to_column_id: @backlog.id, outcome: "fail", count: 1 },
      { from_column_id: @qa.id, to_column_id: @review.id, outcome: "pass", count: 2 }
    ], planned.sort_by { |route| route[:outcome] }
  end

  private

  def move(from, to, actor: nil, actor_type: :human, workflow_run: nil, task: @task, at: Time.current)
    ColumnTransition.create!(board_task: task, from_column: from, to_column: to, actor: actor,
                             actor_type: actor_type, workflow_run: workflow_run, created_at: at)
  end
end
