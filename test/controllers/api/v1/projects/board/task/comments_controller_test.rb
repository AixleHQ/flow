# frozen_string_literal: true

require "test_helper"

module Api
  module V1
  module Projects
    module Board
      module Task
        class CommentsControllerTest < ActionController::TestCase
          setup do
            @company = create(:company)
            @user = create(:user, :onboarding_completed, company: @company)
            @project = create(:project, company: @company, owner: @user)
            @board = create(:board, project: @project)
            @column = create(:board_column, board: @board)
            @task = create(:board_task, board: @board, board_column: @column)
            create(:task_comment, board_task: @task, author: @user)
            sign_in @user
          end

          test "index returns comments json" do
            get :index, params: { project_id: @project.id, task_id: @task.id }

            assert_response :success
          end

          test "create returns comment json" do
            post :create, params: {
              project_id: @project.id,
              task_id: @task.id,
              task_comment: { body: "Hello" }
            }

            assert_response :created
          end

          test "create replies in the thread of a comment on the same task, and refuses one from elsewhere" do
            start = @task.task_comments.first
            post :create, params: { project_id: @project.id, task_id: @task.id,
                                    task_comment: { body: "Reply", parent_id: start.id } }

            assert_response :created
            assert_equal start.id, response.parsed_body["parentId"]

            other = create(:board_task, board: @board, board_column: @column)
            elsewhere = create(:task_comment, board_task: other, author: @user)
            post :create, params: { project_id: @project.id, task_id: @task.id,
                                    task_comment: { body: "Reply", parent_id: elsewhere.id } }

            assert_response :unprocessable_content
            assert_equal "Parent must be a comment on the same task", response.parsed_body["message"]
          end

          test "a comment with replies is not deleted" do
            start = @task.task_comments.first
            create(:task_comment, board_task: @task, author: @user, parent: start)

            delete :destroy, params: { project_id: @project.id, task_id: @task.id, id: start.id }

            assert_response :unprocessable_content
            assert TaskComment.exists?(start.id)
          end
        end
      end
    end
  end
  end
end
