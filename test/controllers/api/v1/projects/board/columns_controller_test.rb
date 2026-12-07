# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    module Projects
      module Board
        class ColumnsControllerTest < ActionController::TestCase
          setup do
            @company = create(:company)
            @user = create(:user, :onboarding_completed, company: @company)
            @project = create(:project, company: @company, owner: @user)
            @board = create(:board, project: @project)
            @col1 = create(:board_column, board: @board, name: "A")
            @col2 = create(:board_column, board: @board, name: "B")
            sign_in @user
          end

          test "index returns columns json" do
            get :index, params: { project_id: @project.id }

            assert_response :success
          end

          test "show returns column json" do
            get :show, params: { project_id: @project.id, id: @col1.id }

            assert_response :success
          end

          test "create returns column json" do
            post :create, params: {
              project_id: @project.id,
              board_column: { name: "Done", purpose: "done" }
            }

            assert_response :created
          end

          test "update returns column json" do
            patch :update, params: {
              project_id: @project.id,
              id: @col1.id,
              board_column: { name: "Renamed" }
            }

            assert_response :success
          end

          test "destroy removes column" do
            delete :destroy, params: { project_id: @project.id, id: @col1.id }

            assert_response :no_content
          end

          test "destroy renumbers the remaining columns in two UPDATEs" do
            col3 = create(:board_column, board: @board, name: "C")
            col4 = create(:board_column, board: @board, name: "D")

            assert_queries_match(/UPDATE "board_columns"/, count: 2) do
              delete :destroy, params: { project_id: @project.id, id: @col2.id }
            end

            assert_response :no_content
            ordered = @board.board_columns.reload.order(:position)
            assert_equal [ @col1.id, col3.id, col4.id ], ordered.map(&:id)
            assert_equal [ 1, 2, 3 ], ordered.map(&:position)
          end

          test "destroy removes the column's transitions in one DELETE per side" do
            task = create(:board_task, board: @board, board_column: @col2)
            hops = [ [ nil, @col1 ], [ @col1, @col2 ], [ @col2, @col1 ], [ @col1, @col2 ], [ @col2, @col1 ], [ @col1, @col2 ] ]
            transitions = hops.map do |from, to|
              ColumnTransition.create!(board_task: task, from_column: from, to_column: to, actor: @user, actor_type: :human)
            end

            assert_queries_match(/DELETE FROM "column_transitions"/, count: 2) do
              delete :destroy, params: { project_id: @project.id, id: @col1.id }
            end

            assert_response :no_content
            assert ColumnTransition.where(id: transitions.map(&:id)).none?
          end

          test "destroy of a column that still holds tasks keeps its transitions" do
            task = create(:board_task, board: @board, board_column: @col1)
            transition = ColumnTransition.create!(board_task: task, from_column: nil, to_column: @col1, actor: @user, actor_type: :human)

            delete :destroy, params: { project_id: @project.id, id: @col1.id }

            assert_response :unprocessable_entity
            assert ColumnTransition.exists?(transition.id)
            assert BoardColumn.exists?(@col1.id)
          end

          test "reorder returns columns json" do
            patch :reorder, params: {
              project_id: @project.id,
              column_ids: [ @col2.id, @col1.id ]
            }

            assert_response :success
            assert_equal [ @col2.id, @col1.id ], @board.board_columns.reload.order(:position).map(&:id)
          end

          # The board settings dialog omits any column that appeared while it was
          # open. Renumbering only the named ones then collided with the ones it
          # did not name, on the (board_id, position) unique index.
          test "reorder with a partial list still lands on one position per column" do
            col3 = create(:board_column, board: @board, name: "C")

            patch :reorder, params: { project_id: @project.id, column_ids: [ col3.id, @col1.id ] }

            assert_response :success
            ordered = @board.board_columns.reload.order(:position)
            assert_equal [ col3.id, @col1.id, @col2.id ], ordered.map(&:id)
            assert_equal [ 1, 2, 3 ], ordered.map(&:position)
          end

          # A column someone else deleted mid-drag, or a repeated id, is a stale
          # payload — not a reason to leave the board's numbering half-written.
          test "reorder ignores unknown and repeated ids" do
            patch :reorder, params: {
              project_id: @project.id,
              column_ids: [ @col2.id, @col2.id, 999_999, @col1.id ]
            }

            assert_response :success
            ordered = @board.board_columns.reload.order(:position)
            assert_equal [ @col2.id, @col1.id ], ordered.map(&:id)
            assert_equal [ 1, 2 ], ordered.map(&:position)
          end

          # == task budgets ==

          def bind(column, workflow)
            ColumnWorkflowBinding.create!(board_column: column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
          end

          test "update saves the column's budget as the default of its workflow" do
            workflow = create(:workflow, scope: @project)
            bind(@col1, workflow)

            patch :update, as: :json, params: { project_id: @project.id, id: @col1.id,
                                                board_column: { budget: { time: 1800, cost: nil, tokens: nil, runs: 3 } } }

            assert_response :success
            assert_equal({ "time" => 1800, "cost" => nil, "tokens" => nil, "runs" => 3 }, response.parsed_body["budget"])
            assert_equal 1800, @project.task_budget_defaults.find_by!(workflow_id: workflow.id).time_budget
          end

          test "two columns on one workflow show one budget and say it is shared" do
            workflow = create(:workflow, scope: @project)
            bind(@col1, workflow)
            bind(@col2, workflow)
            create(:task_budget_default, project: @project, workflow: workflow, runs_budget: 2)

            get :show, params: { project_id: @project.id, id: @col2.id }

            assert_equal 2, response.parsed_body["budget"]["runs"]
            assert response.parsed_body["budgetShared"]
          end

          test "a nested or array budget value is refused and keeps the default" do
            workflow = create(:workflow, scope: @project)
            bind(@col1, workflow)
            create(:task_budget_default, project: @project, workflow: workflow, time_budget: 600)

            [ { time: { a: 1 }, cost: nil, tokens: nil, runs: nil }, { time: [ 5 ], cost: nil, tokens: nil, runs: nil } ].each do |budget|
              patch :update, as: :json, params: { project_id: @project.id, id: @col1.id, board_column: { budget: budget } }

              assert_response :unprocessable_entity
              assert_equal 600, @project.task_budget_defaults.find_by!(workflow_id: workflow.id).time_budget
            end
          end

          test "a budget that is not an object is refused" do
            workflow = create(:workflow, scope: @project)
            bind(@col1, workflow)

            patch :update, as: :json, params: { project_id: @project.id, id: @col1.id, board_column: { budget: [ 5 ] } }

            assert_response :unprocessable_entity
          end

          test "a column without a workflow has no budget and refuses one" do
            patch :update, as: :json, params: { project_id: @project.id, id: @col1.id,
                                                board_column: { budget: { time: 60, cost: nil, tokens: nil, runs: nil } } }

            assert_response :unprocessable_entity
            assert_nil @col1.reload.then { |c| c.budget_default }
          end
        end
      end
    end
  end
end
