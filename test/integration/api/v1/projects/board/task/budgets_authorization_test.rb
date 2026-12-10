# frozen_string_literal: true

require "test_helper"

# Request-level authorization matrix for the API task-budget endpoint, via the shared
# AuthorizationMatrix harness (docs/testing.md §2).
#
# Policy (Api::V1::Projects::Board::Task::BudgetsPolicy < Web::Company::Projects::
#         Board::Task::BudgetsPolicy < Web::Company::ApplicationPolicy):
#   update (write) => project_writable? (project_accessible? && !read_only?)
# `update` is the controller's only action, so this is a single project-write matrix:
# owner / admin / collaborator are allowed (204), the read-only viewer is denied (403),
# and non-members (stranger / foreign admin) are scoped out, because current_project
# resolves through Project.for_user(current_user).find(:project_id) and raises
# RecordNotFound (404) before the policy runs. A project has no auto-created board, so
# board/column/task are built here.
class Api::V1::Projects::Board::Task::BudgetsAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @board  = create(:board, project: @project)
    @column = create(:board_column, board: @board)
    @task   = create(:board_task, board: @board, board_column: @column)
  end

  teardown { teardown_authz }

  test "update is a project write" do
    assert_project_write(transport: :api) do
      patch api_v1_project_task_budget_path(@project, @task), params: { task_budget: { time_budget: 600 } }, as: :json
    end
  end
end
