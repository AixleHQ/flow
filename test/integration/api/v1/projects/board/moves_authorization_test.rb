# frozen_string_literal: true

require "test_helper"

# Request-level authorization matrix for the API moves endpoint, via the shared
# AuthorizationMatrix harness (docs/testing.md §2).
#
# Policy (Api::V1::Projects::Board::MovesPolicy
#          < Web::Company::Projects::Board::MovesPolicy):
#   index (the only action) => project_accessible?  (read)
class Api::V1::Projects::Board::MovesAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    create(:board_column, board: create(:board, project: @project))
  end

  teardown { teardown_authz }

  test "index is a project read" do
    assert_project_read(transport: :api) { get api_v1_project_moves_path(@project, days: 7) }
  end
end
