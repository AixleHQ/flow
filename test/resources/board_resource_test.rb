# frozen_string_literal: true

require "test_helper"

class BoardResourceTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @board = create(:board, project: @project)
  end

  # The columns, their placements and boards, their bindings, their workflows.
  test "bound columns render in a fixed number of queries, however many there are" do
    workflow = create(:workflow, scope: @project, name: "Triage")
    3.times do |i|
      column = create(:board_column, board: @board, name: "Column #{i}")
      ColumnWorkflowBinding.create!(board_column: column, workflow: workflow, created_by: @user)
    end

    columns = nil
    assert_queries_count(5) do
      columns = BoardResource.new(@board, params: { include_columns: true, snake_keys: true }).to_h["board_columns"]
    end

    assert_equal [ "Triage" ] * 3, columns.map { |c| c.dig("workflow_binding", :workflow_name) }
    assert_equal [ 1, 2, 3 ], columns.pluck("position")
    assert_equal [ [ { key: @board.key, name: @board.name } ] ] * 3, columns.pluck("boards")
  end

  test "a board names its key and version" do
    board = BoardResource.new(@board).to_h

    assert_equal [ @board.key, @board.lock_version ], board.values_at("key", "version")
    assert_not board.key?("boardColumns")
  end
end
