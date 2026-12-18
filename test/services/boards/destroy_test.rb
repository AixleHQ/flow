# frozen_string_literal: true

require "test_helper"

class Boards::DestroyTest < ActiveSupport::TestCase
  setup do
    @user = create(:user)
    @project = create(:project, :standalone)
    @dev = create(:board, project: @project, name: "Dev", key: "DEV")
    @qa = create(:board, project: @project, name: "QA", key: "QA")
    @shared = create(:board_column, board: @dev, name: "Ready for QA")
    @qa.place!(@shared)
    @review = create(:board_column, board: @dev, name: "Code review")
    @task = create(:board_task, board_column: @review)
    BoardVisit.record!(@user, @dev)
  end

  test "deleting a board removes the grouping only" do
    assert_equal [ "Code review" ], Boards::Destroy.orphaned_columns(@dev).map(&:name)

    assert_difference -> { BoardColumnPlacement.count } => -2, -> { BoardVisit.count } => -1 do
      Boards::Destroy.new(@dev, actor: @user).call
    end

    assert_not Board.exists?(@dev.id)
    assert_equal @review, @task.reload.board_column
    assert_empty @review.reload.boards
    assert_equal [ @qa ], @shared.reload.boards.to_a
    activity = @project.board_activities.find_by!(event_type: "board_deleted")
    assert_equal({ "board_id" => @dev.id, "name" => "Dev", "key" => "DEV" }, activity.metadata)
    assert_equal @user, activity.actor
  end

  test "the last board is never deleted" do
    Boards::Destroy.new(@qa).call

    error = assert_raises(Boards::LastBoard) { Boards::Destroy.new(@dev.reload).call }

    assert_equal "Cannot delete the last board of this project.", error.message
    assert Board.exists?(@dev.id)
  end
end
