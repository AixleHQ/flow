# frozen_string_literal: true

require "test_helper"

module Api
  module V1
  module Projects
    module Board
      module Task
        class StatisticsControllerTest < ActionController::TestCase
          setup do
            @company = create(:company)
            @user = create(:user, :onboarding_completed, company: @company)
            @project = create(:project, company: @company, owner: @user)
            @board = create(:board, project: @project)
            @column = create(:board_column, board: @board)
            @task = create(:board_task, board: @board, board_column: @column)
            sign_in @user
          end

          test "show returns statistics json" do
            get :show, params: { project_id: @project.id, task_id: @task.id }

            assert_response :success
          end

          test "show returns the tool usage in camelCase" do
            get :show, params: { project_id: @project.id, task_id: @task.id }

            assert_equal({ "totals" => [], "workflows" => [] }, response.parsed_body["toolUsage"])
          end

          test "show returns recorded tool calls" do
            workflow = create(:workflow, scope: @project, name: "Implement")
            step = create(:step, workflow: workflow, name: "Code")
            run = create(:workflow_run, workflow: workflow, project: @project, user: @user, board_task: @task)
            step_run = create(:step_run, workflow_run: run, step: step)
            session = create(:terminal_session, user: @user)
            SessionToolStat.create!(terminal_session: session, step_run: step_run, tool_name: "tracker_get",
                                    calls: 2, failures: 1, duration_ms: 300,
                                    first_called_at: Time.current, last_called_at: Time.current)

            get :show, params: { project_id: @project.id, task_id: @task.id }

            assert_response :success
            usage = response.parsed_body["toolUsage"]
            assert_equal [ { "toolName" => "tracker_get", "calls" => 2, "failures" => 1, "durationMs" => 300 } ], usage["totals"]
            assert_equal "Implement", usage["workflows"].first["workflowName"]
            assert_equal "Code", usage["workflows"].first["steps"].first["stepName"]
          end
        end
      end
    end
  end
  end
end
