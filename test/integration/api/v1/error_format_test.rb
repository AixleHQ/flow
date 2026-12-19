# frozen_string_literal: true

require "test_helper"

# Every error the shared Api::V1::ApplicationController handlers answer carries
# `code` and `message`.
class Api::V1::ErrorFormatTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @board = create(:board, project: @project)
  end

  test "a request without a signed-in session answers unauthenticated" do
    get api_v1_project_entity_version_path(@project, 0)

    assert_response :unauthorized
    assert_equal({ "code" => "unauthenticated", "message" => "Sign in to continue" }, response.parsed_body)
  end

  test "a request without a required parameter answers missing_parameter" do
    sign_in_as(@owner)

    post api_v1_project_view_presets_path(@project), params: {}, as: :json

    assert_response :bad_request
    body = response.parsed_body
    assert_equal "missing_parameter", body["code"]
    assert_match(/board_view_preset/, body["message"])
  end

  test "a record that does not exist answers not_found" do
    sign_in_as(@owner)

    get api_v1_project_entity_version_path(@project, 0)

    assert_response :not_found
    body = response.parsed_body
    assert_equal "not_found", body["code"]
    assert_equal "Record not found", body["message"]
  end

  test "a viewer's write answers not_authorized" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(viewer)
    sign_in_as(viewer)

    post api_v1_project_view_presets_path(@project),
         params: { board_view_preset: { name: "Mine", filters: { priority: "high" } } }, as: :json

    assert_response :forbidden
    body = response.parsed_body
    assert_equal "not_authorized", body["code"]
    assert_equal "Not authorized", body["message"]
  end

  test "a rejected record answers validation_failed with the field errors" do
    sign_in_as(@owner)

    post api_v1_project_view_presets_path(@project),
         params: { board_view_preset: { name: "", filters: { priority: "high" } } }, as: :json

    assert_response :unprocessable_entity
    body = response.parsed_body
    assert_equal "validation_failed", body["code"]
    assert_equal "Name can't be blank", body["message"]
    assert_equal [ "can't be blank" ], body.dig("details", "fields", "name")
  end

  test "a save from a stale version answers stale_version with the current number" do
    sign_in_as(@owner)
    actor = Versions::Actor.ui(@owner)
    agent = create(:agent, scope: @project, title: "One")
    Versions.save!(agent, actor: actor) { agent.update!(title: "Two") }

    post revert_api_v1_project_entity_version_path(@project, agent.entity_versions.find_by(number: 1)),
         params: { base_version: 1 }, as: :json

    assert_response :conflict
    body = response.parsed_body
    assert_equal "stale_version", body["code"]
    assert_match(/newer version \(v2\)/, body["message"])
    assert_equal 2, body.dig("details", "currentVersionNumber")
  end

  test "archiving something still in use answers entity_in_use with its usages" do
    sign_in_as(@owner)
    workflow = create(:workflow, scope: @project)
    usages = [ { workflow: "Release", step: "Deploy" } ]
    Versions.stubs(:archive!).raises(Versions::InUse.new(workflow, usages))

    delete api_v1_project_workflow_path(@project, workflow)

    assert_response :unprocessable_entity
    body = response.parsed_body
    assert_equal "entity_in_use", body["code"]
    assert_match(/used by: Release → Deploy/, body["message"])
    assert_equal [ { "workflow" => "Release", "step" => "Deploy" } ], body.dig("details", "usages")
  end
end
