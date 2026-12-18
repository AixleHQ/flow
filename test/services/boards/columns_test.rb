# frozen_string_literal: true

require "test_helper"

class Boards::ColumnsTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @design = create(:board, project: @project, name: "Design", key: "DES")
    @exec = create(:board, project: @project, name: "Exec", key: "EXE")
    @backlog = create(:board_column, board: @design, name: "Backlog")
    @exec.place!(@backlog)
  end

  test "a column is created on a board, at its end or at a position" do
    done = Boards::Columns.create!(board: @design, name: "Done")
    first = Boards::Columns.create!(board: @design, name: "Inbox", position: 1)

    assert_equal [ first, @backlog, done ], @design.reload.board_columns.to_a
    assert_equal @project, done.project
  end

  test "a name the project already uses is refused, saying where it is" do
    create(:board_column, project: @project, name: "Icebox")

    on_boards = assert_raises(Boards::ColumnNameTaken) { Boards::Columns.create!(board: @design, name: " backlog") }
    on_none = assert_raises(Boards::ColumnNameTaken) { Boards::Columns.create!(board: @exec, name: "ICEBOX") }

    assert_equal "Backlog already exists on Design, Exec. Pick another name.", on_boards.message
    assert_equal "Icebox already exists (not on any board). Pick another name.", on_none.message
    assert_equal "name_taken", on_boards.code
  end

  test "renaming keeps the column's own name free, and refuses another column's" do
    other = create(:board_column, board: @design, name: "Done")

    assert_equal "backlog", Boards::Columns.rename!(@backlog, "backlog").name
    assert_raises(Boards::ColumnNameTaken) { Boards::Columns.rename!(other, "Backlog") }
  end

  test "a column that holds a task, archived or not, is not deleted and its tasks stay" do
    task = create(:board_task, board_column: @backlog, archived_at: 1.hour.ago)

    error = assert_raises(Boards::ColumnHasTasks) { Boards::Columns.destroy!(@backlog) }

    assert_equal "Backlog has 1 archived task. Move it to another column, then delete the column.", error.message
    assert_equal @backlog, task.reload.board_column
  end

  test "an empty column is deleted from every board and the boards close the gap" do
    done = create(:board_column, board: @exec, name: "Done")

    Boards::Columns.destroy!(@backlog)

    assert_not BoardColumn.exists?(@backlog.id)
    assert_equal [ [ done.id, 1 ] ], @exec.reload.board_column_placements.pluck(:board_column_id, :position)
    assert_empty @design.reload.board_column_placements
  end
end
