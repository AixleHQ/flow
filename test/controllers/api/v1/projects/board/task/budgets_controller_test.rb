# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    module Projects
      module Board
        module Task
          class BudgetsControllerTest < ActionController::TestCase
            setup do
              @company = create(:company)
              @user = create(:user, :onboarding_completed, company: @company)
              @project = create(:project, company: @company, owner: @user)
              @board = create(:board, project: @project)
              @task = create(:board_task, board: @board, board_column: create(:board_column, board: @board))
              @workflow = create(:workflow, scope: @project, name: "QA agent")
              sign_in @user
            end

            def entries = response.parsed_body["entries"]

            test "show lists the effective entries in camelCase" do
              create(:task_budget_default, project: @project, workflow: @workflow, time_budget: 1800)

              get :show, params: { project_id: @project.id, task_id: @task.id }

              assert_response :success
              assert_equal [ { "workflowId" => @workflow.id, "workflowName" => "QA agent", "measure" => "time", "limit" => 1800,
                               "spent" => 0, "source" => "inherited", "usedUp" => false, "label" => "QA agent time",
                               "amounts" => "0 s of 30 min" } ], entries
            end

            test "update sets an own limit" do
              patch :update, as: :json, params: { project_id: @project.id, task_id: @task.id, measure: "cost", mode: "limit", limit_value: 500 }

              assert_response :success
              assert_equal [ [ "cost", 500, "own" ] ], entries.map { |e| e.values_at("measure", "limit", "source") }
            end

            test "update switches an inherited limit off for this task and back" do
              create(:task_budget_default, project: @project, runs_budget: 3)

              patch :update, as: :json, params: { project_id: @project.id, task_id: @task.id, measure: "runs", mode: "unlimited" }
              assert_equal [ "unlimited" ], entries.map { |e| e["source"] }

              patch :update, as: :json, params: { project_id: @project.id, task_id: @task.id, measure: "runs", mode: "inherit" }
              assert_equal [ "inherited" ], entries.map { |e| e["source"] }
            end

            test "update refuses a limit that is not a number" do
              patch :update, as: :json, params: { project_id: @project.id, task_id: @task.id, measure: "time", mode: "limit", limit_value: "30" }

              assert_response :unprocessable_entity
              assert_equal [ "The limit must be a whole number" ], response.parsed_body["errors"]
            end

            test "another company's task is not found" do
              other_company = create(:company)
              other_board = create(:board, project: create(:project, company: other_company, owner: create(:user, :admin, company: other_company)))
              other = create(:board_task, board: other_board, board_column: create(:board_column, board: other_board))

              get :show, params: { project_id: @project.id, task_id: other.id }

              assert_response :not_found
            end
          end
        end
      end
    end
  end
end
