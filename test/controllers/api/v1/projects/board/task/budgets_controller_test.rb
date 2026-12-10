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

            def patch_row(**fields)
              patch(:update, as: :json, params: { project_id: @project.id, task_id: @task.id, task_budget: fields })
            end

            test "update writes the task's own limit and answers 204" do
              patch_row(cost_budget: 500, cost_unlimited: false)

              assert_response :no_content
              assert_empty response.body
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

            test "update answers 204 when nothing changes" do
              patch_row(workflow_id: nil, time_budget: nil)
              assert_response :no_content

              patch_row(workflow_id: nil, time_budget: nil)
              assert_response :no_content
              assert_equal 0, @task.task_budgets.count
            end

            test "update refuses a limit the model refuses" do
              [ "soon", 1.5, 0, -5 ].each do |value|
                patch_row(time_budget: value)

                assert_response :unprocessable_entity
              end
              assert_equal 0, @task.task_budgets.count
            end

            test "update refuses a no-limit flag that is not true or false" do
              [ "yes", "true", 1 ].each do |value|
                patch_row(time_unlimited: value)

                assert_response :unprocessable_entity
              end
              assert_equal 0, @task.task_budgets.count
            end

            test "update drops a key that is not a field and a value that is not a scalar" do
              patch_row(time_spend: 5, runs_budget: 2, time_budget: { a: 1 }, cost_budget: [ 5 ])

              assert_response :no_content
              row = @task.task_budgets.find_by!(workflow_id: nil)
              assert_equal [ 2, 0, nil, nil ], [ row.runs_budget, row.time_spend, row.time_budget, row.cost_budget ]
            end

            test "update refuses a workflow id that is not a whole number or null" do
              [ @workflow.id.to_s, 1.5, "" ].each do |value|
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

              patch :update, as: :json, params: { project_id: @project.id, task_id: other.id, task_budget: { time_budget: 60 } }

              assert_response :not_found
            end
          end
        end
      end
    end
  end
end
