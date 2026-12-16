# frozen_string_literal: true

require "test_helper"

# Terminal sessions, assets and folders answer their refusals with `code` and
# `message`, and keep the fields they answered with before.
class Api::V1::ErrorFormatResourcesTest < ActionDispatch::IntegrationTest
  setup do
    mock_temporal_start
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    create(:agent_credential, user: @owner, company: @company, agent_type: "claude_code")
    sign_in_as(@owner)
  end

  def new_session(project_id: @project.id, **extra)
    post api_v1_terminal_sessions_path,
         params: { terminal_session: { project_id: project_id, session_type: "agent_session",
                                       agent_type: "claude_code", mode: "interactive", **extra } }, as: :json
  end

  test "a viewer launching a session answers not_authorized" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(viewer)
    sign_in_as(viewer)

    new_session

    assert_response :forbidden
    assert_equal "not_authorized", response.parsed_body["code"]
    assert_equal "Not authorized", response.parsed_body["message"]
    assert_equal "Not authorized", response.parsed_body["error"]
  end

  test "a runner of another project answers runner_not_available" do
    other = create(:project, company: @company, owner: @owner)
    runner = create(:runner, company: @company, project: other)

    with_feature(:external_runners, true) { new_session(runner_id: runner.id) }

    assert_response :forbidden
    body = response.parsed_body
    assert_equal "runner_not_available", body["code"]
    assert_equal body["message"], body["error"]
  end

  test "deleting a session that is still active answers session_not_deletable" do
    session = create(:terminal_session, user: @owner, project: @project, state: "ready")

    delete api_v1_terminal_session_path(session), as: :json

    assert_response :bad_request
    assert_equal "session_not_deletable", response.parsed_body["code"]
    assert_equal "Cannot delete active session", response.parsed_body["error"]
  end

  test "a launch the session service stops answers session_stopped" do
    SessionService.stubs(:create_and_start).raises(SessionAdmissionService::Stopped, "This company is suspended")

    new_session

    assert_response :unprocessable_entity
    assert_equal "session_stopped", response.parsed_body["code"]
    assert_equal "This company is suspended", response.parsed_body["message"]
    assert_equal "This company is suspended", response.parsed_body["error"]
  end

  test "a selected MCP server with an unsafe URL answers unsafe_mcp_url" do
    SessionService.stubs(:create_and_start).raises(SessionService::UnsafeMcpUrlError, "That URL is not allowed")

    new_session

    assert_response :unprocessable_entity
    assert_equal "unsafe_mcp_url", response.parsed_body["code"]
    assert_equal "That URL is not allowed", response.parsed_body["error"]
  end

  test "an invalid state in an action that never rescued it still surfaces as a server error" do
    session = create(:terminal_session, :auth_setup, user: @owner, company: @company, state: "failed")
    Sessions::Lifecycle.stubs(:reset_auth).raises(TerminalSession::InvalidStateError, "cannot reset")

    assert_raises(TerminalSession::InvalidStateError) { post reset_api_v1_terminal_session_path(session), as: :json }
  end

  test "an agent that cannot start answers agent_credential_unavailable" do
    SessionService.stubs(:create_and_start).raises(AgentCredential::PreflightError.new(message: "Connect an agent first"))

    new_session

    assert_response :unprocessable_entity
    assert_equal "agent_credential_unavailable", response.parsed_body["code"]
    assert_equal "Connect an agent first", response.parsed_body["error"]
  end

  {
    "project" => -> { bulk_actions_api_v1_project_assets_path(@project) },
    "company" => -> { bulk_actions_api_v1_company_assets_path }
  }.each do |scope, path|
    test "a #{scope} bulk action without its type answers missing_parameter" do
      post instance_exec(&path), params: { asset_ids: [ 1 ] }, as: :json

      assert_response :bad_request
      assert_equal "missing_parameter", response.parsed_body["code"]
      assert_equal "action_type is required", response.parsed_body["message"]
      assert_equal "action_type is required", response.parsed_body["error"]
    end

    test "a #{scope} bulk action of an unknown type answers unknown_action" do
      post instance_exec(&path), params: { action_type: "explode", asset_ids: [ 1 ] }, as: :json

      assert_response :bad_request
      assert_equal "unknown_action", response.parsed_body["code"]
      assert_equal "Unknown action", response.parsed_body["error"]
    end
  end

  test "a task asset that is not an uploaded file answers invalid_parameter" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))

    post api_v1_project_task_assets_path(@project, task), params: { task_asset: { file: "not-a-file" } }, as: :json

    assert_response :unprocessable_entity
    assert_equal "invalid_parameter", response.parsed_body["code"]
    assert_equal "file must be an uploaded file", response.parsed_body["error"]
  end

  test "a folder under a missing parent answers invalid_path, in a project and in the company" do
    post api_v1_project_folders_path(@project), params: { folder: { path: "dashboard/specs" } }, as: :json
    project_body = response.parsed_body
    post api_v1_company_folders_path, params: { folder: { path: "shared/specs" } }, as: :json
    company_body = response.parsed_body

    assert_response :unprocessable_entity
    [ project_body, company_body ].each do |body|
      assert_equal "invalid_path", body["code"]
      assert_equal "Parent folder does not exist.", body["message"]
      assert_equal "Parent folder does not exist.", body["error"]
    end
  end

  test "a folder that already exists answers path_taken" do
    create(:folder, path: "dashboard", scope: @project, created_by: @owner)

    post api_v1_project_folders_path(@project), params: { folder: { path: "dashboard" } }, as: :json

    assert_response :unprocessable_entity
    assert_equal "path_taken", response.parsed_body["code"]
    assert_equal response.parsed_body["message"], response.parsed_body["error"]
  end
end
