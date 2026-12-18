# frozen_string_literal: true

require "test_helper"

# Request-level authorization matrix for Api::V1::Projects::BoardsController
# (docs/testing.md §2): reads are project reads, writes are project writes.
class Api::V1::Projects::BoardsAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @board = create(:board, project: @project, name: "Dev", key: "DEV")
    @column = create(:board_column, board: @board, name: "Backlog")
  end

  teardown { teardown_authz }

  test "index and show are project reads" do
    assert_project_read(transport: :api) { get api_v1_project_keyed_boards_path(@project) }
    assert_project_read(transport: :api) { get api_v1_project_keyed_board_path(@project, "DEV") }
  end

  # The allowed roles pass authorization and reach the name check (422): the
  # first one creates the board, the next ones find the name taken.
  test "create is a project write" do
    assert_project_write(transport: :api, allowed: :unprocessable_entity) do
      post api_v1_project_keyed_boards_path(@project), params: { name: "Dev", column_ids: [ @column.id ] }, as: :json
    end
  end

  test "update is a project write" do
    assert_project_write(transport: :api) do
      patch api_v1_project_keyed_board_path(@project, "DEV"),
            params: { version: @board.reload.lock_version, name: "Dev" }, as: :json
    end
  end

  test "destroy is a project write (allowed roles hit the last-board refusal)" do
    assert_project_write(transport: :api, allowed: :unprocessable_entity) do
      delete api_v1_project_keyed_board_path(@project, "DEV")
    end
  end
end
