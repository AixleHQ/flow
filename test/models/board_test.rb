# frozen_string_literal: true

require "test_helper"

class BoardTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @owner = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @owner)
  end

  # == Validations ==

  test "valid with a name and a project; the key comes from the name" do
    board = Board.new(name: "Sprint Board", project: @project)

    assert_predicate board, :valid?
    assert_equal "SPR", board.key
  end

  test "invalid without name or project" do
    assert_predicate Board.new(project: @project).tap(&:valid?).errors[:name], :present?
    assert_predicate Board.new(name: "Board", key: "BO").tap(&:valid?).errors[:project], :present?
  end

  test "a project holds several boards, each with its own name and key" do
    create(:board, project: @project, name: "Dev", key: "DEV")

    assert_predicate Board.new(project: @project, name: "QA", key: "QA"), :valid?
    assert_predicate Board.new(project: @project, name: "dev", key: "DV").tap(&:valid?).errors[:name], :present?
    assert_predicate Board.new(project: @project, name: "Ops", key: "dev").tap(&:valid?).errors[:key], :present?
    assert_predicate Board.new(project: create(:project, company: @company, owner: @owner), name: "Dev", key: "DEV"), :valid?
  end

  test "a key is 2–5 letters or digits and never MAP" do
    %w[A ABCDEF A-B MAP].each do |key|
      assert_predicate Board.new(project: @project, name: "B #{key}", key: key).tap(&:valid?).errors[:key], :present?, key
    end
    assert_equal "AB1", Board.create!(project: @project, name: "Board", key: " ab1 ").key
  end

  # == Associations ==

  test "destroying project destroys its boards" do
    create(:board, project: @project)
    create(:board, project: @project)

    assert_difference("Board.count", -2) { @project.destroy }
  end

  test "deleting a board removes its placements, never its columns or tasks" do
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    task = create(:board_task, board_column: column)

    board.destroy!

    assert_predicate column.reload, :persisted?
    assert_equal column, task.reload.board_column
    assert_empty column.boards
  end

  test "a board's columns and tasks are those of the columns it holds, in its order" do
    board = create(:board, project: @project)
    other = create(:board, project: @project)
    later = create(:board_column, board: board, name: "Later")
    first = create(:board_column, board: board, name: "First", position: 1)
    elsewhere = create(:board_column, board: other)
    task = create(:board_task, board_column: first)
    create(:board_task, board_column: elsewhere)

    assert_equal [ first, later ], board.board_columns.to_a
    assert_equal [ [ "First", 1 ], [ "Later", 2 ] ], board.ordered_columns.map { |c| [ c.name, c.board_position ] }
    assert_equal [ task ], board.board_tasks.to_a
  end

  test "a column is placed once, at the end or at a position, and removed without leaving a gap" do
    board = create(:board, project: @project)
    a = create(:board_column, board: board, name: "A")
    b = create(:board_column, board: board, name: "B")
    c = create(:board_column, project: @project, name: "C")

    board.place!(c, position: 1)
    board.place!(a)

    assert_equal [ c.id, a.id, b.id ], board.ordered_column_ids
    board.remove!(a)
    assert_equal [ [ c.id, 1 ], [ b.id, 2 ] ], board.board_column_placements.reload.pluck(:board_column_id, :position)
  end

  test "a column of another project cannot be placed" do
    board = create(:board, project: @project)
    foreign = create(:board_column, project: create(:project, company: @company, owner: @owner))

    assert_raises(ActiveRecord::RecordInvalid) { board.place!(foreign) }
  end

  # == create_from_preset ==

  test "create_from_preset makes the project's first board, Default (DEF), from the preset's columns" do
    board = Board.create_from_preset(project: @project, preset_key: :dev_team)

    assert_equal [ "Default", "DEF", "dev_team" ], [ board.name, board.key, board.preset_origin ]
    assert_equal 7, board.board_columns.count
    assert_equal "Backlog", board.board_columns.first.name
    assert_equal @project, board.board_columns.first.project
  end

  test "create_from_columns creates the columns in list order with their purposes" do
    board = Board.create_from_columns(project: @project, columns: [
      { name: "Backlog", purpose: "Waiting." },
      { "name" => "Review", "purpose" => "Being reviewed." }
    ])

    assert_nil board.preset_origin
    assert_equal [ [ "Backlog", 1, "Waiting." ], [ "Review", 2, "Being reviewed." ] ],
                 board.ordered_columns.map { |c| [ c.name, c.board_position, c.purpose ] }
  end

  test "create_from_preset raises for invalid preset" do
    assert_raises(ActiveRecord::RecordNotFound) do
      Board.create_from_preset(project: @project, preset_key: :nonexistent)
    end
  end

  # == Ransack ==

  test "ransackable attributes and associations" do
    assert_includes Board.ransackable_attributes, "key"
    assert_includes Board.ransackable_associations, "board_columns"
  end
end
