# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    module Projects
      module Board
        class ActivitiesControllerTest < ActionController::TestCase
          setup do
            @company = create(:company)
            @user = create(:user, :onboarding_completed, company: @company)
            @project = create(:project, company: @company, owner: @user)
            @board = create(:board, project: @project)
            @column = create(:board_column, board: @board)
            @task = create(:board_task, board: @board, board_column: @column)
            BoardActivity.create!(
              project: @project,
              board_task: @task,
              actor: @user,
              event_type: :task_created,
              actor_type: :human
            )
            sign_in @user
          end

          test "index returns paginated activities json" do
            get :index, params: { project_id: @project.id }

            assert_response :success
          end

          test "index with a board leaves out the activity of tasks the board does not show" do
            other = create(:board, project: @project, key: "OPS")
            elsewhere = create(:board_task, board_column: create(:board_column, board: other))
            BoardActivity.create!(project: @project, board_task: elsewhere, actor: @user, event_type: :task_created,
                                  actor_type: :human)

            get :index, params: { project_id: @project.id, board: @board.key }

            assert_response :success
            assert_equal [ @task.id ], response.parsed_body["items"].pluck("boardTaskId")

            get :index, params: { project_id: @project.id }

            assert_equal [ @task.id, elsewhere.id ].sort, response.parsed_body["items"].pluck("boardTaskId").sort
          end
        end
      end
    end
  end
end
