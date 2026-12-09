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

            def patch_row(**fields) = patch(:update, as: :json, params: { project_id: @project.id, task_id: @task.id }.merge(fields))

            test "update writes the task's own limit and returns the row" do
              patch_row(cost_budget: 500, cost_unlimited: false)

              assert_response :success
              assert_equal [ nil, 500, false ], response.parsed_body.values_at("workflowId", "costBudget", "costUnlimited")
              assert_equal 500, @task.task_budgets.find_by!(workflow_id: nil).cost_budget
            end

            test "update writes the row of one workflow" do
              patch_row(workflow_id: @workflow.id, time_budget: 600)

              assert_equal 600, @task.task_budgets.find_by!(workflow_id: @workflow.id).time_budget
            end

            test "update switches an inherited limit off for this task, and a nil limit takes it back" do
              create(:task_budget_default, project: @project, runs_budget: 3)

              patch_row(runs_budget: nil, runs_unlimited: true)
              assert_predicate @task.task_budgets.find_by!(workflow_id: nil), :runs_unlimited

              patch_row(runs_budget: nil, runs_unlimited: false)
              assert_not @task.task_budgets.find_by!(workflow_id: nil).runs_unlimited
            end

            test "update refuses a limit that is not a number, and a nested value" do
              [ "30", { a: 1 }, [ 5 ] ].each do |value|
                patch_row(time_budget: value)

                assert_response :unprocessable_entity
              end
              assert_equal 0, @task.task_budgets.count
            end

            test "update refuses a key that is not a field of the row" do
              patch_row(time_spend: 5)

              assert_response :unprocessable_entity
              assert_equal 0, @task.task_budgets.count
            end

            test "update refuses a workflow id that is not a whole number or null" do
              [ @workflow.id.to_s, 1.5, [ @workflow.id ], {} ].each do |value|
                patch_row(workflow_id: value, time_budget: 600)

                assert_response :unprocessable_entity
              end
              assert_equal 0, @task.task_budgets.count
            end

            test "update refuses a workflow of another project" do
              other = create(:workflow, scope: create(:project, company: @company, owner: @user))

              patch_row(workflow_id: other.id, time_budget: 600)

              assert_response :unprocessable_entity
            end

            test "another company's task is not found" do
              other_company = create(:company)
              other_board = create(:board, project: create(:project, company: other_company, owner: create(:user, :admin, company: other_company)))
              other = create(:board_task, board: other_board, board_column: create(:board_column, board: other_board))

              patch :update, as: :json, params: { project_id: @project.id, task_id: other.id, time_budget: 60 }

              assert_response :not_found
            end
          end
        end
      end
    end
  end
end
