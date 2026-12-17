# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::WorkflowRunAssetsTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @run = create(:workflow_run, workflow: create(:workflow, scope: @project), project: @project, user: @owner)
    sign_in_as(@owner)
  end

  test "lists a shared output with its public link" do
    output = create(:workflow_run_asset, workflow_run: @run)
    output.share!

    get api_v1_project_workflow_run_workflow_run_assets_path(@project, @run), as: :json

    assert_response :success
    assert_equal output.share_url, response.parsed_body.first["shareUrl"]
  end

  test "unshare stops a public link working" do
    output = create(:workflow_run_asset, workflow_run: @run)
    token = output.share!

    delete share_api_v1_project_workflow_run_workflow_run_asset_path(@project, @run, output), as: :json

    assert_response :success
    assert_nil response.parsed_body["shareUrl"]
    assert_nil PubliclyShareable.find_shared(token)
  end

  test "destroy deletes an output of an ended run with its stored file" do
    run = create(:workflow_run, :completed, workflow: @run.workflow, project: @project, user: @owner)
    output = create(:workflow_run_asset, workflow_run: run)
    output.update!(file: WorkflowRunAssetUploader.upload(StringIO.new("dossier"), :store))
    stored = output.file

    delete api_v1_project_workflow_run_workflow_run_asset_path(@project, run, output), as: :json

    assert_response :no_content
    assert_nil WorkflowRunAsset.find_by(id: output.id)
    assert_not stored.exists?
  end

  test "destroy refuses an output of a run that has not ended" do
    output = create(:workflow_run_asset, workflow_run: @run)

    delete api_v1_project_workflow_run_workflow_run_asset_path(@project, @run, output), as: :json

    assert_response :unprocessable_entity
    assert_equal "run_not_ended", response.parsed_body["code"]
    assert_match(/once the run has ended/, response.parsed_body["message"])
    assert_match(/once the run has ended/, response.parsed_body["message"])
    assert WorkflowRunAsset.exists?(output.id)
  end
end
