# frozen_string_literal: true

require "test_helper"

# Request-level authorization matrix for Web::Company::Projects::ColumnMapsController,
# via the shared AuthorizationMatrix harness (docs/testing.md §2).
#
# Policy (Web::Company::Projects::ColumnMapsPolicy):
#   show? => project_accessible?  (read)
#
# The map is read-only: every role that can open the project reads it, the
# viewer included; strangers and foreign-company users are scoped out (404).
class Web::Company::Projects::ColumnMapsAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    create(:board_column, board: create(:board, project: @project))
  end

  teardown { teardown_authz }

  test "show is a project read" do
    assert_project_read { get company_project_board_map_path(@project) }
  end
end
