# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    module Projects
      class BoardsControllerTest < ActionController::TestCase
        setup do
          @company = create(:company)
          @user = create(:user, :onboarding_completed, company: @company)
          @project = create(:project, company: @company, owner: @user)
          @dev = create(:board, project: @project, name: "Dev", key: "DEV")
          @review = create(:board_column, board: @dev, name: "Code review")
          @ready = create(:board_column, board: @dev, name: "Ready for QA")
          sign_in @user
        end

        test "index lists the boards with their columns in board order" do
          qa = create(:board, project: @project, name: "QA", key: "QA")
          qa.place!(@ready)

          get :index, params: { project_id: @project.id }

          assert_response :success
          assert_equal [ [ "DEV", [ "Code review", "Ready for QA" ] ], [ "QA", [ "Ready for QA" ] ] ],
                       response.parsed_body.map { |b| [ b["key"], b["boardColumns"].pluck("name") ] }
        end

        test "show finds the board by key and names the columns only it holds" do
          get :show, params: { project_id: @project.id, key: "dev" }

          assert_response :success
          assert_equal [ "Code review", "Ready for QA" ], response.parsed_body["orphanedColumnNames"]
          assert_equal @dev.lock_version, response.parsed_body["version"]
        end

        test "an unknown key is refused with the boards the project has" do
          get :show, params: { project_id: @project.id, key: "OPS" }

          assert_response :unprocessable_entity
          assert_equal({ "code" => "unknown_board", "message" => "no board OPS: this project has Dev (DEV)." },
                       response.parsed_body)
        end

        test "create makes a board from project columns and new ones" do
          post :create, params: { project_id: @project.id, name: "QA", column_ids: [ @ready.id ],
                                  new_columns: [ { name: "Testing" } ] }, as: :json

          assert_response :created
          assert_equal "QA", response.parsed_body["key"]
          assert_equal [ "Ready for QA", "Testing" ], response.parsed_body["boardColumns"].pluck("name")
        end

        test "create answers a taken key with its code" do
          post :create, params: { project_id: @project.id, name: "Ops", key: "DEV", column_ids: [ @ready.id ] }, as: :json

          assert_response :unprocessable_entity
          assert_equal({ "code" => "invalid_key", "message" => "DEV is already used by Dev." }, response.parsed_body)
        end

        test "create refuses a column id of another project" do
          foreign = create(:board_column, board: create(:board, project: create(:project, :standalone)))

          post :create, params: { project_id: @project.id, name: "Ops", column_ids: [ foreign.id ] }, as: :json

          assert_response :not_found
          assert_not @project.boards.exists?(key: "OPS")
        end

        test "update with a stale version is a conflict" do
          stale = @dev.lock_version
          @dev.update!(name: "Development")

          patch :update, params: { project_id: @project.id, key: "DEV", version: stale, column_ids: [ @review.id ] }, as: :json

          assert_response :conflict
          assert_equal "board_conflict", response.parsed_body["code"]
          assert_equal [ "Code review", "Ready for QA" ], @dev.reload.ordered_columns.map(&:name)
        end

        test "update replaces the columns and returns the new version" do
          patch :update, params: { project_id: @project.id, key: "DEV", version: @dev.lock_version,
                                   column_ids: [ @ready.id, @review.id ] }, as: :json

          assert_response :success
          assert_equal [ "Ready for QA", "Code review" ], response.parsed_body["boardColumns"].pluck("name")
          assert_equal @dev.reload.lock_version, response.parsed_body["version"]
        end

        test "destroy deletes the board and keeps its columns" do
          create(:board, project: @project, name: "QA", key: "QA")

          delete :destroy, params: { project_id: @project.id, key: "DEV" }

          assert_response :no_content
          assert_equal 2, @project.board_columns.count
        end

        test "destroy refuses the last board" do
          delete :destroy, params: { project_id: @project.id, key: "DEV" }

          assert_response :unprocessable_entity
          assert_equal "last_board", response.parsed_body["code"]
        end
      end
    end
  end
end
