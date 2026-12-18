# frozen_string_literal: true

require "test_helper"

class Webhooks::GitlabControllerTest < ActionController::TestCase
  setup do
    @controller = Webhooks::GitlabController.new
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @integration = create(:integration, :gitlab, :active, company: @company, connected_by: @user)

    @webhook_secret = "a" * 64
    @repository = create(:repository,
      full_name: "group/app",
      integration: @integration,
      webhook_secret: @webhook_secret,
      scope: @project)
  end

  # == Authentication ==

  test "rejects request when path_with_namespace is missing" do
    post_json({})
    assert_response :unauthorized
  end

  test "rejects request when repository is not found" do
    post_json({ "project" => { "path_with_namespace" => "unknown/repo" } },
      token: @webhook_secret)
    assert_response :unauthorized
  end

  test "rejects request when X-Gitlab-Token header is missing" do
    payload = pipeline_payload(status: "success")
    @request.headers["X-Gitlab-Event"] = "Pipeline Hook"
    post :receive, body: payload.to_json, format: :json
    assert_response :unauthorized
  end

  test "rejects request when token does not match" do
    post_json(pipeline_payload(status: "success"), token: "wrongtoken")
    assert_response :unauthorized
  end

  test "rejects request when repository has no webhook_secret" do
    @repository.update!(webhook_secret: nil)
    post_json(pipeline_payload(status: "success"), token: @webhook_secret)
    assert_response :unauthorized
  end

  # Two companies can attach the same GitLab project, each with its own hook.
  test "a delivery belongs to the repository whose secret it carries" do
    other_company = create(:company)
    other_user = create(:user, company: other_company)
    other_secret = "b" * 64
    other = create(:repository, full_name: "group/app", webhook_secret: other_secret,
                                scope: create(:project, company: other_company, owner: other_user),
                                integration: create(:integration, :gitlab, :active, company: other_company,
                                                                                     connected_by: other_user))

    assert_enqueued_with(job: ResolveGitlabPipelineJob,
      args: [ { repository_id: other.id, pipeline_id: 7000, status: "success" } ]) do
      post_json(pipeline_payload(status: "success", pipeline_id: 7000), token: other_secret, event: "Pipeline Hook")
    end
  end

  test "a repository whose secret cannot be decrypted does not fail the deliveries of the others naming the project" do
    other_company = create(:company)
    other_user = create(:user, company: other_company)
    other_secret = "b" * 64
    other = create(:repository, full_name: "group/app", webhook_secret: other_secret,
                                scope: create(:project, company: other_company, owner: other_user),
                                integration: create(:integration, :gitlab, :active, company: other_company,
                                                                                     connected_by: other_user))
    @repository.update_columns(encrypted_webhook_secret: "not-a-ciphertext")

    assert_enqueued_with(job: ResolveGitlabPipelineJob,
      args: [ { repository_id: other.id, pipeline_id: 7000, status: "success" } ]) do
      post_json(pipeline_payload(status: "success", pipeline_id: 7000), token: other_secret, event: "Pipeline Hook")
    end
    assert_response :ok
  end

  test "rejects a delivery to a repository whose secret cannot be decrypted" do
    @repository.update_columns(encrypted_webhook_secret: "not-a-ciphertext")

    assert_no_enqueued_jobs { post_json(pipeline_payload(status: "success"), token: @webhook_secret) }
    assert_response :unauthorized
  end

  test "accepts a delivery by the plaintext secret a pod of the previous release wrote" do
    @repository.update_columns(webhook_secret: "c" * 64, encrypted_webhook_secret: nil)

    post_json(pipeline_payload(status: "success"), token: "c" * 64)
    assert_response :ok
  end

  test "accepts request with correct token" do
    post_json({ "project" => { "path_with_namespace" => "group/app" },
                "object_kind" => "pipeline",
                "object_attributes" => { "id" => 1, "status" => "running" } },
      token: @webhook_secret,
      event: "push")
    assert_response :ok
  end

  # == Event routing ==

  test "does not enqueue job for non-terminal pipeline status" do
    payload = pipeline_payload(status: "running")

    assert_no_enqueued_jobs do
      post_json(payload, token: @webhook_secret, event: "Pipeline Hook")
    end

    assert_response :ok
  end

  test "enqueues ResolveGitlabPipelineJob when pipeline succeeds" do
    payload = pipeline_payload(status: "success", pipeline_id: 5000)

    assert_enqueued_with(job: ResolveGitlabPipelineJob,
      args: [ { repository_id: @repository.id, pipeline_id: 5000,
                status: "success" } ]) do
      post_json(payload, token: @webhook_secret, event: "Pipeline Hook")
    end

    assert_response :ok
  end

  test "enqueues ResolveGitlabPipelineJob when pipeline fails" do
    payload = pipeline_payload(status: "failed", pipeline_id: 5001)

    assert_enqueued_with(job: ResolveGitlabPipelineJob,
      args: [ { repository_id: @repository.id, pipeline_id: 5001,
                status: "failed" } ]) do
      post_json(payload, token: @webhook_secret, event: "Pipeline Hook")
    end

    assert_response :ok
  end

  test "enqueues ResolveGitlabPipelineJob when pipeline is canceled" do
    payload = pipeline_payload(status: "canceled", pipeline_id: 5002)

    assert_enqueued_with(job: ResolveGitlabPipelineJob,
      args: [ { repository_id: @repository.id, pipeline_id: 5002,
                status: "canceled" } ]) do
      post_json(payload, token: @webhook_secret, event: "Pipeline Hook")
    end

    assert_response :ok
  end

  # The reconciliation sweep resolves on `skipped` too, and counts it as a pass.
  test "enqueues ResolveGitlabPipelineJob when pipeline is skipped" do
    payload = pipeline_payload(status: "skipped", pipeline_id: 5003)

    assert_enqueued_with(job: ResolveGitlabPipelineJob,
      args: [ { repository_id: @repository.id, pipeline_id: 5003, status: "skipped" } ]) do
      post_json(payload, token: @webhook_secret, event: "Pipeline Hook")
    end

    assert_response :ok
  end

  test "does not wrap a JSON delivery under the gitlab gem's module" do
    post_json(pipeline_payload(status: "success"), token: @webhook_secret)

    assert_response :ok
    assert_not @controller.params.key?("gitlab")
  end

  test "returns ok for unknown event type" do
    post_json({ "project" => { "path_with_namespace" => "group/app" } },
      token: @webhook_secret,
      event: "Push Hook")
    assert_response :ok
  end

  # == pull request events ==

  test "a comment on a merge request is queued when a pull-request trigger waits on the repository" do
    create(:trigger_binding, project: @project, workflow: create(:workflow, scope: @project), created_by: @user,
                             event_type: "pull_request.comment.created", repository: @repository)
    payload = { "project" => { "path_with_namespace" => "group/app" }, "object_kind" => "note",
                "user" => { "id" => 31, "username" => "ada" },
                "merge_request" => { "iid" => 4, "title" => "Add retries", "source_branch" => "retries" },
                "object_attributes" => { "id" => 77, "note" => "Rename this", "noteable_type" => "MergeRequest",
                                         "system" => false, "action" => "create" } }

    assert_enqueued_with(job: PullRequests::ProcessEventJob) do
      post_json(payload, token: @webhook_secret, event: "Note Hook")
    end
    assert_response :ok
  end

  test "a merge request event is dropped while no pull-request trigger waits on the repository" do
    payload = { "project" => { "path_with_namespace" => "group/app" }, "object_kind" => "merge_request",
                "user" => { "id" => 31, "username" => "ada" },
                "object_attributes" => { "iid" => 4, "action" => "approval" } }

    assert_no_enqueued_jobs { post_json(payload, token: @webhook_secret, event: "Merge Request Hook") }
    assert_response :ok
  end

  private

  def pipeline_payload(status:, pipeline_id: 1234)
    {
      "object_kind" => "pipeline",
      "object_attributes" => { "id" => pipeline_id, "status" => status },
      "project" => { "path_with_namespace" => "group/app" },
      "merge_request" => nil
    }
  end

  def post_json(payload, token: nil, event: "Pipeline Hook")
    @request.headers["X-Gitlab-Token"] = token if token
    @request.headers["X-Gitlab-Event"] = event
    @request.env["CONTENT_TYPE"] = "application/json"
    post :receive, body: payload.to_json
  end
end
