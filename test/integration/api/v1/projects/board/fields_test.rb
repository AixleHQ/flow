# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::Board::FieldsTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @board = create(:board, project: @project)
    @column = create(:board_column, board: @board)
    sign_in_as(@user)
  end

  test "a field is defined, edited, reordered and deleted, and a task's values follow it" do
    post api_v1_project_fields_path(@project),
         params: { boardField: { label: "Stage", fieldType: "enum", options: %w[pilot live] } }, as: :json
    assert_response :created
    stage = response.parsed_body
    assert_equal [ "stage", "enum", %w[pilot live] ], stage.values_at("key", "fieldType", "options")

    post api_v1_project_fields_path(@project), params: { boardField: { label: "Start date", fieldType: "date" } }, as: :json
    start = response.parsed_body

    post api_v1_project_tasks_path(@project),
         params: { boardTask: { title: "Pilot it", boardColumnId: @column.id,
                                fields: { "stage" => "pilot", "start_date" => "2026-12-20" } } }, as: :json
    assert_response :created
    assert_equal({ "stage" => "pilot", "start_date" => "2026-12-20" }, response.parsed_body["fields"])
    task_id = response.parsed_body["id"]

    patch api_v1_project_task_path(@project, task_id), params: { boardTask: { fields: { "stage" => "launch" } } }, as: :json
    assert_response :unprocessable_entity
    assert_equal "Stage (stage) must be one of: pilot, live", response.parsed_body["message"]

    patch api_v1_project_field_path(@project, stage["id"]), params: { boardField: { key: "phase" } }, as: :json
    assert_response :unprocessable_entity

    patch reorder_api_v1_project_fields_path(@project), params: { fieldIds: [ start["id"], stage["id"] ] }, as: :json
    assert_equal %w[start_date stage], response.parsed_body.pluck("key")

    delete api_v1_project_field_path(@project, stage["id"])
    assert_response :no_content
    get api_v1_project_task_path(@project, task_id)
    assert_equal({ "start_date" => "2026-12-20" }, response.parsed_body["fields"])
  end

  test "a field that is not valid is refused with the reason" do
    post api_v1_project_fields_path(@project),
         params: { boardField: { key: "Start Date", label: "Start", fieldType: "datetime" } }, as: :json

    assert_response :unprocessable_entity
    assert_equal %w[fieldType key], response.parsed_body.dig("details", "fields").keys.sort
  end
end
