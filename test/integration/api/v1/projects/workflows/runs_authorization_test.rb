# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::Workflows::RunsAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @workflow = create(:workflow, scope: @project)
  end

  teardown { teardown_authz }

  test "index is a project read" do
    assert_project_read(transport: :api) { get api_v1_project_workflow_runs_path(@project, @workflow) }
  end
end
