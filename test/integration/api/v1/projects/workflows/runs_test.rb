# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::Workflows::RunsTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @workflow = create(:workflow, scope: @project)
    sign_in_as(@owner)
  end

  def run_of(workflow, *traits, **attributes)
    create(:workflow_run, *traits, workflow: workflow, project: @project, user: @owner, **attributes)
  end

  def listed_ids = response.parsed_body["entries"].pluck("id")

  test "lists the workflow's runs newest first, and no other workflow's" do
    older = run_of(@workflow, created_at: 2.days.ago)
    newer = run_of(@workflow, created_at: 1.day.ago)
    run_of(create(:workflow, scope: @project))

    get api_v1_project_workflow_runs_path(@project, @workflow)

    assert_response :success
    assert_equal [ newer.id, older.id ], listed_ids
    assert_equal 2, response.parsed_body["total"]
    assert_nil response.parsed_body["next_page"]
  end

  test "pages, sorts and filters by status" do
    first = run_of(@workflow, :completed, created_at: 3.days.ago)
    second = run_of(@workflow, :completed, created_at: 2.days.ago)
    run_of(@workflow, :cancelled, created_at: 1.day.ago)
    query = { status: "completed", q: { s: "created_at asc" }, per_page: 1 }

    get api_v1_project_workflow_runs_path(@project, @workflow, **query)
    assert_equal [ first.id ], listed_ids
    assert_equal 2, response.parsed_body["next_page"]

    get api_v1_project_workflow_runs_path(@project, @workflow, **query, page: 2)
    assert_equal [ second.id ], listed_ids
    assert_nil response.parsed_body["next_page"]
  end

  test "an archived workflow still lists its runs" do
    run = run_of(@workflow, :completed)
    @workflow.update!(deleted_at: Time.current)

    get api_v1_project_workflow_runs_path(@project, @workflow)

    assert_equal [ run.id ], listed_ids
  end

  test "a workflow of another project is not found" do
    other = create(:workflow, scope: create(:project, company: @company, owner: @owner))

    get api_v1_project_workflow_runs_path(@project, other)

    assert_response :not_found
  end
end
