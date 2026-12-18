# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    module Projects
      class BoardControllerTest < ActionController::TestCase
        setup do
          @company = create(:company)
          @user = create(:user, :onboarding_completed, company: @company)
          @project = create(:project, company: @company, owner: @user)
          sign_in @user
        end

        test "create sets up the project's first board" do
          post :create, params: { project_id: @project.id, board: { name: "Main" } }

          assert_response :created
          board = @project.boards.sole
          assert_equal %w[Default DEF], [ board.name, board.key ]
          assert_equal "DEF", response.parsed_body["key"]
        end

        test "create from a preset places the preset's columns on the first board" do
          post :create, params: { project_id: @project.id, board: { preset: "dev_team", name: "Project Board" } }

          assert_response :created
          board = @project.boards.sole
          assert_equal "DEF", board.key
          assert_equal BoardPresets.find("dev_team")[:columns].map { |c| c[:name] }, board.ordered_columns.map(&:name)
        end

        test "create is refused once the project has a board" do
          create(:board, project: @project)

          post :create, params: { project_id: @project.id, board: { name: "Second" } }

          assert_response :unprocessable_entity
          assert_equal 1, @project.boards.count
        end

        test "update renames the project's only board" do
          board = create(:board, project: @project)

          patch :update, params: { project_id: @project.id, board: { name: "Renamed" } }

          assert_response :success
          assert_equal "Renamed", board.reload.name
          assert_equal board.key, response.parsed_body["key"]
          assert_equal board.lock_version, response.parsed_body["version"]
        end

        test "destroy refuses the last board" do
          board = create(:board, project: @project)

          delete :destroy, params: { project_id: @project.id }

          assert_response :unprocessable_entity
          assert_equal({ "code" => "last_board", "message" => Boards::LastBoard.new.message }, response.parsed_body)
          assert ::Board.exists?(board.id)
        end

        test "destroy of one of two boards removes its placements only" do
          create(:board, project: @project, key: "DEF")
          board = create(:board, project: @project, key: "OPS")
          column = create(:board_column, board: board)
          task = create(:board_task, board_column: column)

          delete :destroy, params: { project_id: @project.id, board: "ops" }

          assert_response :no_content
          assert_not ::Board.exists?(board.id)
          assert_equal 0, BoardColumnPlacement.where(board_id: board.id).count
          assert BoardColumn.exists?(column.id)
          assert BoardTask.exists?(task.id)
        end

        test "destroy in a project of two boards names the board" do
          create(:board, project: @project, key: "DEF")
          create(:board, project: @project, key: "OPS")

          delete :destroy, params: { project_id: @project.id }

          assert_response :unprocessable_entity
          assert_equal "board_required", response.parsed_body["code"]
          assert_equal 2, @project.boards.count
        end
      end
    end
  end
end
