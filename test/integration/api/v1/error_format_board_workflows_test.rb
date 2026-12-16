# frozen_string_literal: true

require "test_helper"

# Workflow, board, task, chat-code and AWS endpoints answer their refusals with
# `code` and `message`, and keep the fields they answered with before.
class Api::V1::ErrorFormatBoardWorkflowsTest < ActionDispatch::IntegrationTest
  setup do
    mock_temporal_start
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @board = create(:board, project: @project)
    @column = create(:board_column, board: @board)
    @workflow = create(:workflow, scope: @project)
    sign_in_as(@owner)
  end

  def assert_error(status, code, message = nil)
    assert_response status
    body = response.parsed_body
    assert_equal code, body["code"]
    assert_equal message, body["message"] if message
    body
  end

  def assert_legacy_error(body)
    assert_equal body["message"], body["error"]
  end

  def assert_legacy_errors(body)
    assert_equal [ body["message"] ], body["errors"]
  end

  def workflow_path(*) = api_v1_project_workflow_path(@project, @workflow)

  # ---- workflows ----

  test "deleting a workflow with active runs answers workflow_has_active_runs" do
    create(:workflow_run, :running, workflow: @workflow, project: @project, user: @owner)

    delete workflow_path, as: :json

    assert_legacy_error assert_error(:unprocessable_entity, "workflow_has_active_runs",
                                     "Cannot delete workflow with active runs")
  end

  test "a workflow update that is rejected answers validation_failed" do
    patch workflow_path, params: { workflow: { name: "" }, base_version: @workflow.current_version_number }, as: :json

    body = assert_error(:unprocessable_entity, "validation_failed")
    assert body.dig("details", "fields", "name").present?
    assert body["errors"].present?
  end

  test "a step the record rejects answers validation_failed" do
    post api_v1_project_workflow_steps_path(@project, @workflow), params: { step: { name: "" } }, as: :json

    body = assert_error(:unprocessable_entity, "validation_failed")
    assert body.dig("details", "fields", "name").present?
    assert_equal body["message"], body["error"]
    assert body["errors"].present?
  end

  test "a step with a runner the project cannot use answers runner_refused" do
    post api_v1_project_workflow_steps_path(@project, @workflow),
         params: { step: { name: "Deploy", runner_id: 0 } }, as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "runner_refused")
  end

  # ---- triggers ----

  test "a trigger of an unknown kind answers unsupported_trigger_kind" do
    post api_v1_project_workflow_triggers_path(@project, @workflow), params: { trigger: { kind: "carrier_pigeon" } }, as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "unsupported_trigger_kind",
                                      "Unsupported trigger kind: carrier_pigeon")
  end

  test "a column trigger on a project with no board answers board_missing" do
    boardless = create(:project, company: @company, owner: @owner)
    workflow = create(:workflow, scope: boardless)

    post api_v1_project_workflow_triggers_path(boardless, workflow), params: { trigger: { kind: "column" } }, as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "board_missing")
  end

  test "a trigger whose schedule could not be set answers scheduling_failed" do
    WorkflowTriggers::Creator.stubs(:call).raises(Temporalio::Error.new("temporal is down"))

    post api_v1_project_workflow_triggers_path(@project, @workflow), params: { trigger: { kind: "webhook" } }, as: :json

    body = assert_error(:bad_gateway, "scheduling_failed")
    assert_match(/scheduling it failed.*temporal is down/, body["message"])
    assert_legacy_errors body
  end

  test "changing Run as on a column trigger answers run_as_not_applicable" do
    patch api_v1_project_workflow_trigger_path(@project, @workflow, 1, kind: "column"),
          params: { trigger: { run_as_user_id: @owner.id } }, as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "run_as_not_applicable")
  end

  # ---- drafts and aggregate ----

  test "a draft the workflow refuses answers draft_refused" do
    WorkflowDrafts.stubs(:open!).raises(WorkflowDrafts::Error, "A draft is already open")

    post api_v1_project_workflow_draft_path(@project, @workflow), as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "draft_refused", "A draft is already open")
  end

  test "applying a draft over a changed original answers live_changed with both versions" do
    WorkflowDrafts.open!(@workflow, actor: Versions::Actor.ui(@owner), aggregate: nil)
    WorkflowDrafts.stubs(:apply!).raises(WorkflowDrafts::LiveChanged.new(1, 3))

    post apply_api_v1_project_workflow_draft_path(@project, @workflow), as: :json

    body = assert_error(:conflict, "live_changed")
    assert_equal({ "baseVersionNumber" => 1, "liveVersionNumber" => 3 }, body["details"])
    assert_equal [ 1, 3 ], body.values_at("baseVersionNumber", "liveVersionNumber")
    assert_legacy_error body
  end

  test "an aggregate save that is invalid answers workflow_invalid" do
    WorkflowAggregateSave.stubs(:new).raises(WorkflowAggregateSave::Invalid, "Step 2 has no name")

    patch api_v1_project_workflow_aggregate_path(@project, @workflow),
          params: { aggregate: { name: "Release" }, base_version: 1 }, as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "workflow_invalid", "Step 2 has no name")
  end

  # ---- board ----

  test "a board preset that does not exist answers invalid_preset" do
    boardless = create(:project, company: @company, owner: @owner)

    post api_v1_project_board_path(boardless), params: { board: { preset: "nope" } }, as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "invalid_preset", "Invalid preset key")
  end

  test "a field the record rejects answers validation_failed" do
    post api_v1_project_fields_path(@project), params: { board_field: { label: "", field_type: "number" } }, as: :json

    body = assert_error(:unprocessable_entity, "validation_failed")
    assert body["errors"].present?
  end

  test "deleting a column that still has cards answers not_destroyed" do
    create(:board_task, board: @board, board_column: @column)

    delete api_v1_project_column_path(@project, @column), as: :json

    body = assert_error(:unprocessable_entity, "not_destroyed")
    assert body["errors"].present?
    assert_equal body["errors"].to_sentence, body["message"]
  end

  test "a column budget with no workflow bound answers invalid_budget" do
    patch api_v1_project_column_path(@project, @column),
          params: { board_column: { budget: { cost_budget: 5 } } }, as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "invalid_budget")
  end

  test "a task budget with a workflow id that is not a number answers invalid_budget" do
    task = create(:board_task, board: @board, board_column: @column)

    patch api_v1_project_task_budget_path(@project, task), params: { task_budget: { workflow_id: "abc" } }, as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "invalid_budget",
                                      "workflow_id must be a whole number or empty")
  end

  # ---- tasks ----

  test "a task the record rejects answers validation_failed" do
    post api_v1_project_tasks_path(@project), params: { board_task: { title: "" } }, as: :json

    body = assert_error(:unprocessable_entity, "validation_failed")
    assert body["errors"].present?
  end

  test "bulk actions name what is missing" do
    post bulk_actions_api_v1_project_tasks_path(@project), params: {}, as: :json
    assert_legacy_errors assert_error(:bad_request, "missing_parameter", "action_type is required")

    post bulk_actions_api_v1_project_tasks_path(@project), params: { action_type: "explode" }, as: :json
    assert_legacy_errors assert_error(:bad_request, "unknown_action", "Unknown action")

    post bulk_actions_api_v1_project_tasks_path(@project), params: { action_type: "archive" }, as: :json
    assert_legacy_errors assert_error(:bad_request, "missing_parameter", "task_ids is required")

    post bulk_actions_api_v1_project_tasks_path(@project),
         params: { action_type: "move_to_column", task_ids: [ 1 ] }, as: :json
    assert_legacy_errors assert_error(:bad_request, "missing_parameter", "column_id is required")

    post bulk_actions_api_v1_project_tasks_path(@project),
         params: { action_type: "move_to_column", task_ids: [ 1 ], column_id: 0 }, as: :json
    assert_legacy_errors assert_error(:not_found, "not_found", "Column not found")
  end

  test "a task whose workflow cannot start answers workflow_not_started" do
    task = create(:board_task, board: @board, board_column: @column)
    TaskService.stubs(:trigger_workflow).returns({ error: "No agent credentials" })

    post trigger_workflow_api_v1_project_task_path(@project, task), as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "workflow_not_started", "No agent credentials")
  end

  # ---- comments ----

  test "a comment the record rejects answers validation_failed" do
    task = create(:board_task, board: @board, board_column: @column)

    post api_v1_project_task_comments_path(@project, task), params: { task_comment: { body: "" } }, as: :json

    assert_legacy_error assert_error(:unprocessable_content, "validation_failed")
  end

  test "editing someone else's comment answers not_authorized" do
    task = create(:board_task, board: @board, board_column: @column)
    other = create(:user, :onboarding_completed, company: @company)
    comment = create(:task_comment, board_task: task, author: other)

    patch api_v1_project_task_comment_path(@project, task, comment), params: { task_comment: { body: "mine now" } }, as: :json

    body = assert_error(:forbidden, "not_authorized", "Not authorized")
    assert_legacy_error body
  end

  test "a comment with replies cannot be deleted" do
    task = create(:board_task, board: @board, board_column: @column)
    comment = create(:task_comment, board_task: task, author: @owner)
    create(:task_comment, board_task: task, author: @owner, parent: comment)

    delete api_v1_project_task_comment_path(@project, task, comment), as: :json

    assert_legacy_error assert_error(:unprocessable_content, "comment_has_replies",
                                     "A comment with replies cannot be deleted. Edit it instead.")
  end

  # ---- chat codes and AWS ----

  test "a connect code for an unknown messenger answers connect_code_refused" do
    post api_v1_project_chat_connect_codes_path(@project), params: { provider: "carrier_pigeon", channel: "x" }, as: :json

    assert_legacy_errors assert_error(:unprocessable_entity, "connect_code_refused")
  end

  test "starting an AWS connection without its URL answers missing_parameter" do
    post api_v1_cloud_aws_connection_path, params: {}, as: :json

    body = assert_error(:unprocessable_entity, "missing_parameter", "start_url is required")
    assert_equal "missing_parameter", body["error"]
  end
end
