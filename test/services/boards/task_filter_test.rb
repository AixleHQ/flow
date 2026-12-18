# frozen_string_literal: true

require "test_helper"

class Boards::TaskFilterTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @dev = create(:board, project: @project, name: "Dev", key: "DEV")
    @qa = create(:board, project: @project, name: "QA", key: "QA")
    @review = create(:board_column, board: @dev, name: "Code review")
    @testing = create(:board_column, board: @qa, name: "Testing")
    @icebox = create(:board_column, project: @project, name: "Icebox")
    @on_dev = create(:board_task, board_column: @review, title: "Fix login", task_type: :bug)
    @on_qa = create(:board_task, board_column: @testing, title: "Check export")
    @unplaced = create(:board_task, board_column: @icebox, title: "Someday")
  end

  def filtered(**filters)
    Boards::TaskFilter.apply(@project.board_tasks, project: @project, filters: filters).order(:id).to_a
  end

  test "boards and no board narrow to tasks in their columns, together as either" do
    assert_equal [ @on_qa ], filtered(board_ids: [ @qa.id ])
    assert_equal [ @unplaced ], filtered(no_board: "true")
    assert_equal [ @on_dev, @unplaced ], filtered(board_ids: [ @dev.id.to_s ], no_board: true)
  end

  test "columns, type and search narrow the list; a number finds its task" do
    assert_equal [ @on_qa, @unplaced ], filtered(column_ids: [ @testing.id, @icebox.id ])
    assert_equal [ @on_dev ], filtered(task_type: "bug")
    assert_equal [ @on_qa ], filtered(search: "export")
    assert_equal [ @unplaced ], filtered(search: "##{@unplaced.number}")
  end

  test "no filters keep every task" do
    assert_equal [ @on_dev, @on_qa, @unplaced ], filtered
  end
end
