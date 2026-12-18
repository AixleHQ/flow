# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::ColumnMapsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @dev = create(:board, project: @project, name: "Dev", key: "DEV")
    @qa_board = create(:board, project: @project, name: "QA", key: "QA")
    @backlog = create(:board_column, board: @dev, name: "Backlog")
    @review = create(:board_column, board: @dev, name: "Code review")
    @ready = create(:board_column, board: @qa_board, name: "Ready for QA")
    @testing = create(:board_column, board: @qa_board, name: "Testing")
    @dev.place!(@ready)
    @icebox = create(:board_column, project: @project, name: "Icebox")
    sign_in_as(@user)
  end

  test "the map lists every column once in map order, each with its count and boards" do
    create_list(:board_task, 2, board_column: @review)
    create(:board_task, board_column: @ready)
    create(:board_task, board_column: @icebox)
    create(:board_task, board_column: @testing, archived_at: Time.current)

    get company_project_board_map_path(@project)

    assert_inertia_page "Projects/Board/ColumnMapPage"
    columns = inertia.props[:columns]
    assert_equal [ "Backlog", "Code review", "Ready for QA", "Testing", "Icebox" ], columns.pluck("name")
    assert_equal [ 0, 2, 1, 0, 1 ], columns.pluck("tasksCount")
    assert_equal [ %w[DEV], %w[DEV], %w[DEV QA], %w[QA], [] ],
                 columns.map { |column| column["boards"].pluck("key").sort }
    assert_equal [ 7, 14, 30 ], inertia.props[:movesWindows]
    assert_equal 14, inertia.props[:movesWindow]
    refute_empty inertia.props[:cableStream].to_s
  end

  test "the boards come in creation order with their columns in board order and their active task count" do
    create(:board_task, board_column: @review)
    create(:board_task, board_column: @ready)
    create(:board_task, board_column: @testing, archived_at: Time.current)
    @qa_board.reorder_columns!([ @testing.id, @ready.id ])

    get company_project_board_map_path(@project)

    assert_equal [
      { "id" => @dev.id, "key" => "DEV", "name" => "Dev", "columnIds" => [ @backlog.id, @review.id, @ready.id ], "tasksCount" => 2 },
      { "id" => @qa_board.id, "key" => "QA", "name" => "QA", "columnIds" => [ @testing.id, @ready.id ], "tasksCount" => 1 }
    ], inertia.props[:boards]
  end

  test "the recent board keys are the boards this person opened, the latest first" do
    travel_to(2.hours.ago) { BoardVisit.record!(@user, @qa_board) }
    travel_to(1.hour.ago) { BoardVisit.record!(@user, @dev) }
    BoardVisit.record!(create(:user, company: @company), @qa_board)

    get company_project_board_map_path(@project)

    assert_equal %w[DEV QA], inertia.props[:recentBoardKeys]
  end
end
