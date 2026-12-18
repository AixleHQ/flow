# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::Board::MovesTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD, name: "Dana Reviewer")
    @project = create(:project, company: @company, owner: @user)
    board = create(:board, project: @project)
    @review = create(:board_column, board: board, name: "Code review")
    @qa = create(:board_column, board: board, name: "Ready for QA")
    @task = create(:board_task, board_column: @qa, title: "Fix the login form")
    sign_in_as(@user)
  end

  test "the map's moves arrive in camelCase with the window they cover" do
    ColumnTransition.create!(board_task: @task, from_column: @review, to_column: @qa, actor: @user, actor_type: :human)
    @task.gates.create!(gate_type: :review, creator: @user, on_fail_column: @review)

    get api_v1_project_moves_path(@project, days: 30)

    assert_response :success
    body = response.parsed_body
    assert_equal 30, body["days"]
    arc = body["observed"].sole
    assert_equal [ @review.id, @qa.id, "people", nil, nil, 1 ],
                 arc.values_at("fromColumnId", "toColumnId", "kind", "workflowId", "workflowName", "count")
    assert_equal [ [ @task.number, "Fix the login form", "Dana Reviewer" ] ],
                 arc["recent"].map { |move| move.values_at("number", "title", "actor") }
    assert_equal [ { "fromColumnId" => @qa.id, "toColumnId" => @review.id, "outcome" => "fail", "count" => 1 } ],
                 body["planned"]

    get api_v1_project_moves_path(@project, days: 5)

    assert_equal 14, response.parsed_body["days"]
  end
end
