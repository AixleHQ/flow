# frozen_string_literal: true

require "test_helper"

class BoardColumnTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @owner = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @owner)
    @board = create(:board, project: @project, name: "Dev", key: "DEV", created_at: 2.days.ago)
  end

  # == Validations ==

  test "valid with a name and a project, on no board" do
    assert_predicate BoardColumn.new(name: "Backlog", project: @project), :valid?
  end

  test "invalid without name or project" do
    assert_predicate BoardColumn.new(project: @project).tap(&:valid?).errors[:name], :present?
    assert_predicate BoardColumn.new(name: "Backlog").tap(&:valid?).errors[:project], :present?
  end

  test "a name is unique in the project, whatever its case and spaces" do
    create(:board_column, board: @board, name: "Backlog")

    duplicate = BoardColumn.new(name: " backlog ", project: @project)

    assert_not duplicate.valid?
    assert_equal [ "Backlog already exists on Dev. Pick another name." ], duplicate.errors[:base]
    assert_predicate BoardColumn.new(name: "Backlog", project: create(:project, company: @company, owner: @owner)), :valid?
  end

  # == Associations ==

  test "a column sits on every board that places it, in board creation order" do
    qa = create(:board, project: @project, name: "QA", key: "QA")
    column = create(:board_column, board: qa)
    @board.place!(column)

    assert_equal [ @board, qa ], column.boards.to_a
  end

  test "a column that holds a task is not destroyed" do
    column = create(:board_column, board: @board)
    create(:board_task, board_column: column)

    assert_not column.destroy
    assert_predicate column.reload, :persisted?
  end

  # == Order ==

  test "the project's order: boards in creation order, each column once at its first place, then columns on no board" do
    qa = create(:board, project: @project, name: "QA", key: "QA")
    icebox = create(:board_column, project: @project, name: "Icebox")
    testing = create(:board_column, board: qa, name: "Testing")
    done = create(:board_column, board: @board, name: "Done")
    ready = create(:board_column, board: @board, name: "Ready", position: 1)
    qa.place!(done, position: 1)

    assert_equal [ ready, done, testing, icebox ], @project.board_columns.in_project_order.to_a
  end

  test "named finds a column by its name, whatever its case and spaces" do
    column = create(:board_column, board: @board, name: "Code review")

    assert_equal [ column ], @project.board_columns.named("  CODE REVIEW ").to_a
  end

  # == Task counts ==

  test "with_tasks_count counts each column's active tasks in one query" do
    backlog = create(:board_column, board: @board, name: "Backlog")
    done = create(:board_column, board: @board, name: "Done")
    create(:board_column, board: @board, name: "Empty")
    create_list(:board_task, 2, board_column: backlog)
    create(:board_task, board_column: done)
    create(:board_task, board_column: done, archived_at: Time.current)

    counts = nil
    # One query for every column: the board header would otherwise pay a count per column.
    assert_queries_count(1) do
      counts = @board.ordered_columns.with_tasks_count.map { |c| [ c.name, c[:tasks_count] ] }
    end

    assert_equal [ [ "Backlog", 2 ], [ "Done", 1 ], [ "Empty", 0 ] ], counts
  end

  # == Ransack ==

  test "ransackable_attributes returns expected fields" do
    assert_includes BoardColumn.ransackable_attributes, "name"
    assert_includes BoardColumn.ransackable_attributes, "purpose"
  end
end
