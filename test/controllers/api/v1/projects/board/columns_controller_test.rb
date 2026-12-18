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
            assert_equal [ @col1.id, @col2.id ], response.parsed_body.pluck("id")
            assert_equal [ [ { "key" => @board.key, "name" => @board.name } ] ] * 2, response.parsed_body.pluck("boards")
          end

          test "index with a board lists that board's columns in its order" do
            other = create(:board, project: @project, key: "OPS")
            col3 = create(:board_column, board: other, name: "C")
            other.place!(@col1)

            get :index, params: { project_id: @project.id, board: "ops" }

            assert_response :success
            assert_equal [ [ col3.id, 1 ], [ @col1.id, 2 ] ], response.parsed_body.map { |c| [ c["id"], c["position"] ] }
          end

          test "show returns column json" do
            get :show, params: { project_id: @project.id, id: @col1.id }

            assert_response :success
          end

          test "a column of another project is not found" do
            foreign = create(:board_column, board: create(:board, project: create(:project, company: @company, owner: @user)),
                                            name: "Elsewhere")

            get :show, params: { project_id: @project.id, id: foreign.id }
            assert_response :not_found

            patch :update, params: { project_id: @project.id, id: foreign.id, board_column: { name: "Taken over" } }
            assert_response :not_found

            delete :destroy, params: { project_id: @project.id, id: foreign.id }
            assert_response :not_found
            assert_equal "Elsewhere", foreign.reload.name
          end

          test "create returns column json" do
            post :create, params: {
              project_id: @project.id,
              board_column: { name: "Done", purpose: "done" }
            }

            assert_response :created
            assert_equal 3, response.parsed_body["position"]
            assert_equal [ @col1.id, @col2.id, response.parsed_body["id"] ], @board.ordered_column_ids
          end

          test "create in a project of two boards names the board" do
            create(:board, project: @project, key: "OPS")

            assert_no_difference -> { BoardColumn.count } do
              post :create, params: { project_id: @project.id, board_column: { name: "Done" } }
            end

            assert_response :unprocessable_entity
            assert_equal "board_required", response.parsed_body["code"]
            assert_equal Boards::BoardRequired.new(@project.boards.to_a).message, response.parsed_body["message"]
          end

          test "create with a board places the column on that board" do
            other = create(:board, project: @project, key: "OPS")

            post :create, params: { project_id: @project.id, board: "OPS", board_column: { name: "Deploy" } }

            assert_response :created
            column = @project.board_columns.find(response.parsed_body["id"])
            assert_equal [ column.id ], other.ordered_column_ids
            assert_not @board.holds?(column)
            assert_equal [ { "key" => "OPS", "name" => other.name } ], response.parsed_body["boards"]
          end

          test "create refuses a name another column of the project holds" do
            post :create, params: { project_id: @project.id, board_column: { name: " a " } }

            assert_response :unprocessable_entity
            assert_equal "name_taken", response.parsed_body["code"]
            assert_equal Boards::ColumnNameTaken.new(@col1).message, response.parsed_body["message"]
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

            assert_queries_match(/UPDATE "board_column_placements"/, count: 2) do
              delete :destroy, params: { project_id: @project.id, id: @col2.id }
            end

            assert_response :no_content
            assert_equal [ [ @col1.id, 1 ], [ col3.id, 2 ], [ col4.id, 3 ] ],
                         @board.ordered_columns.map { |c| [ c.id, c.board_position ] }
          end

          test "destroy keeps the column's transitions, with no column" do
            task = create(:board_task, board: @board, board_column: @col2)
            into = ColumnTransition.create!(board_task: task, from_column: nil, to_column: @col1, actor: @user, actor_type: :human)
            out = ColumnTransition.create!(board_task: task, from_column: @col1, to_column: @col2, actor: @user, actor_type: :human)

            delete :destroy, params: { project_id: @project.id, id: @col1.id }

            assert_response :no_content
            assert_nil into.reload.to_column_id
            assert_nil out.reload.from_column_id
            assert_equal @col2.id, out.to_column_id
          end

          test "destroy of a column that still holds tasks is refused" do
            task = create(:board_task, board: @board, board_column: @col1)
            transition = ColumnTransition.create!(board_task: task, from_column: nil, to_column: @col1, actor: @user, actor_type: :human)

            delete :destroy, params: { project_id: @project.id, id: @col1.id }

            assert_response :unprocessable_entity
            assert_equal({ "code" => "column_has_tasks", "message" => "A has 1 task. Move it to another column, then delete the column." },
                         response.parsed_body)
            assert ColumnTransition.exists?(transition.id)
            assert BoardColumn.exists?(@col1.id)
          end

          test "destroy of a column that holds only an archived task is refused" do
            create(:board_task, board: @board, board_column: @col1, archived_at: 1.day.ago)

            delete :destroy, params: { project_id: @project.id, id: @col1.id }

            assert_response :unprocessable_entity
            assert_equal "A has 1 archived task. Move it to another column, then delete the column.", response.parsed_body["message"]
            assert BoardColumn.exists?(@col1.id)
          end

          test "destroy removes the column from every board that holds it" do
            other = create(:board, project: @project, key: "OPS")
            other.place!(@col1)

            delete :destroy, params: { project_id: @project.id, id: @col1.id }

            assert_response :no_content
            assert_equal [ @col2.id ], @board.ordered_column_ids
            assert_empty other.ordered_column_ids
          end

          test "reorder returns columns json" do
            patch :reorder, params: {
              project_id: @project.id,
              column_ids: [ @col2.id, @col1.id ]
            }

            assert_response :success
            assert_equal [ @col2.id, @col1.id ], @board.ordered_column_ids
            assert_equal [ [ @col2.id, 1 ], [ @col1.id, 2 ] ], response.parsed_body.map { |c| [ c["id"], c["position"] ] }
          end

          test "reorder in a project of two boards changes only the board it names" do
            other = create(:board, project: @project, key: "OPS")
            other.place!(@col1)
            other.place!(@col2)

            patch :reorder, params: { project_id: @project.id, column_ids: [ @col2.id, @col1.id ] }
            assert_response :unprocessable_entity
            assert_equal "board_required", response.parsed_body["code"]

            patch :reorder, params: { project_id: @project.id, board: "OPS", column_ids: [ @col2.id, @col1.id ] }
            assert_response :success
            assert_equal [ @col2.id, @col1.id ], other.ordered_column_ids
            assert_equal [ @col1.id, @col2.id ], @board.ordered_column_ids
          end

          # The board settings dialog omits any column that appeared while it was
          # open. Renumbering only the named ones then collided with the ones it
          # did not name, on the (board_id, position) unique index of the placements.
          test "reorder with a partial list still lands on one position per column" do
            col3 = create(:board_column, board: @board, name: "C")

            patch :reorder, params: { project_id: @project.id, column_ids: [ col3.id, @col1.id ] }

            assert_response :success
            assert_equal [ [ col3.id, 1 ], [ @col1.id, 2 ], [ @col2.id, 3 ] ],
                         @board.ordered_columns.map { |c| [ c.id, c.board_position ] }
          end

          # A column someone else deleted mid-drag, or a repeated id, is a stale
          # payload — not a reason to leave the board's numbering half-written.
          test "reorder ignores unknown and repeated ids" do
            patch :reorder, params: {
              project_id: @project.id,
              column_ids: [ @col2.id, @col2.id, 999_999, @col1.id ]
            }

            assert_response :success
            assert_equal [ [ @col2.id, 1 ], [ @col1.id, 2 ] ], @board.ordered_columns.map { |c| [ c.id, c.board_position ] }
          end

          # == task budgets ==

          def bind(column, workflow)
            ColumnWorkflowBinding.create!(board_column: column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
          end

          test "update saves the column's budget as the default of its workflow" do
            workflow = create(:workflow, scope: @project)
            bind(@col1, workflow)

            patch :update, as: :json, params: { project_id: @project.id, id: @col1.id,
                                                board_column: { budget: { time_budget: 1800, cost_budget: nil, runs_budget: 3 } } }

            assert_response :success
            default = @project.task_budget_defaults.find_by!(workflow_id: workflow.id)
            assert_equal [ 1800, nil, 3 ], [ default.time_budget, default.cost_budget, default.runs_budget ]
          end

          test "a budget value the model refuses is refused and keeps the default" do
            workflow = create(:workflow, scope: @project)
            bind(@col1, workflow)
            create(:task_budget_default, project: @project, workflow: workflow, time_budget: 600)

            [ "soon", 1.5, -5 ].each do |value|
              patch :update, as: :json, params: { project_id: @project.id, id: @col1.id, board_column: { budget: { time_budget: value } } }

              assert_response :unprocessable_entity
              assert_equal 600, @project.task_budget_defaults.find_by!(workflow_id: workflow.id).time_budget
            end
          end

          test "a key outside the budget fields and a nested value are dropped" do
            workflow = create(:workflow, scope: @project)
            bind(@col1, workflow)
            create(:task_budget_default, project: @project, workflow: workflow, time_budget: 600)

            patch :update, as: :json, params: { project_id: @project.id, id: @col1.id,
                                                board_column: { budget: { runs_budget: 4, time_spend: 9, cost_budget: { a: 1 } } } }

            assert_response :success
            default = @project.task_budget_defaults.find_by!(workflow_id: workflow.id)
            assert_equal [ 600, 4, nil ], [ default.time_budget, default.runs_budget, default.cost_budget ]
          end

          test "a column without a workflow has no budget and refuses one" do
            patch :update, as: :json, params: { project_id: @project.id, id: @col1.id,
                                                board_column: { budget: { time_budget: 60 } } }

            assert_response :unprocessable_entity
            assert_equal 0, @project.task_budget_defaults.count
          end
        end
      end
    end
  end
end
