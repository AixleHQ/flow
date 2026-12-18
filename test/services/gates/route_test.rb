# frozen_string_literal: true

require "test_helper"

class Gates::RouteTest < ActiveSupport::TestCase
  setup do
    company = create(:company)
    @project = create(:project, company: company, owner: create(:user, company: company))
    @review = create(:board_column, board: create(:board, project: @project), name: "Review")
    @shipped = create(:board_column, board: create(:board, project: @project), name: "Shipped")
  end

  test "finds each named column among the columns of every board of the project" do
    route = Gates::Route.columns(@project, on_pass: " Shipped ", on_fail: "Review")

    assert_equal({ on_pass_column: @shipped, on_fail_column: @review }, route)
    assert_equal({ on_pass_column: nil, on_fail_column: nil }, Gates::Route.columns(@project, on_pass: "", on_fail: nil))
  end

  test "refuses a name that is no column of the project, listing the project's columns" do
    other_project = create(:project, company: @project.company, owner: @project.owner)
    create(:board_column, board: create(:board, project: other_project), name: "Elsewhere")

    error = assert_raises(Gates::Route::UnknownColumn) do
      Gates::Route.columns(@project, on_pass: "Elsewhere", on_fail: nil)
    end

    assert_equal "on_pass: no column 'Elsewhere' in this project. Columns: Review, Shipped", error.message
  end
end
