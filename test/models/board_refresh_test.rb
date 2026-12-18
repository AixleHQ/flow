# frozen_string_literal: true

require "test_helper"

class BoardRefreshTest < ActiveSupport::TestCase
  include ActionCable::TestHelper

  setup do
    user = create(:user, :with_company)
    @project = create(:project, company: user.companies.first, owner: user)
    @dev = create(:board, project: @project)
    @qa = create(:board, project: @project)
    @ops = create(:board, project: @project)
    @shared = create(:board_column, board: @dev)
    @qa.place!(@shared)
    Board.where(project: @project).update_all(updated_at: 1.hour.ago)
  end

  test "inside a unit of work each board that holds the column refreshes once, when the work is done" do
    seen_during_work = nil

    Rails.application.executor.wrap do
      3.times { BoardRefresh.request_columns(@shared.id) }
      seen_during_work = refreshed_boards
    end

    assert_empty seen_during_work, "no refresh while the work is still running"
    assert_equal [ @dev.id, @qa.id ].sort, refreshed_boards.sort
  end

  test "outside a unit of work the boards and the project's tasks stream refresh at once" do
    assert_broadcasts(stream(@dev), 1) do
      assert_broadcasts(stream([ @project, :tasks ]), 1) { BoardRefresh.request_columns(@shared) }
    end
    assert_no_broadcasts(stream(@ops)) { BoardRefresh.request_board(@dev) }
  end

  test "a unit of work that asked for no refresh ends without touching the database" do
    assert_no_queries { Rails.application.executor.wrap { nil } }
  end

  test "a refresh leaves the board's version alone" do
    version = @dev.reload.lock_version

    BoardRefresh.request_project(@project)

    assert_equal version, @dev.reload.lock_version
    assert_equal [ @dev.id, @qa.id, @ops.id ].sort, refreshed_boards.sort
  end

  private

  def refreshed_boards = Board.where(project: @project).where(updated_at: 1.minute.ago..).pluck(:id)

  def stream(streamable) = InertiaCable::Streams::StreamName.stream_name_from(streamable)
end
