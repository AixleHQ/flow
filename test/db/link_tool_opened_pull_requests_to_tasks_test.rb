# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261130170352_link_tool_opened_pull_requests_to_tasks")

class LinkToolOpenedPullRequestsToTasksTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @integration = create(:integration, :github, :active, company: @company, project: @project)
    @repository = create(:repository, scope: @project, integration: @integration, full_name: "acme/api")
    board = create(:board, project: @project)
    @task = create(:board_task, board: board, board_column: create(:board_column, board: board, name: "Doing", position: 1))
    @workflow = create(:workflow, scope: @project, name: "Implement")
  end

  def migrate
    migration = LinkToolOpenedPullRequestsToTasks.new
    migration.suppress_messages { migration.up }
  end

  def operation(run, number, key:, operation: "create", state: "succeeded")
    PullRequestOperation.create!(
      integration: @integration, repository: @repository, operation_key: key, operation: operation, state: state,
      request_digest: "d", pull_request_number: number.to_s, workflow_run_id: run&.id, workflow_id: @workflow.id,
      result: { "pull_request" => { "number" => number, "title" => "Change #{number}",
                                    "url" => "https://github.com/acme/api/pull/#{number}" } }
    )
  end

  test "links a pull request opened through a tool to the task of its run, as a trigger would" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: @task)
    operation(run, 12, key: "k1")

    migrate

    link = @task.external_resources.sole
    identity = PullRequests::EventPipeline.external_resource(@repository, 12, nil)
    assert_equal [ ExternalResource::PULL_REQUEST, identity["provider"], identity["instance"], identity["external_id"] ],
                 [ link.kind, link.provider, link.instance, link.external_id ]
    assert_equal [ "agent", "Implement", "Change 12", "https://github.com/acme/api/pull/12" ],
                 [ link.data["opened_by"], link.data["workflow_name"], link.data["title"], link.url ]
  end

  test "leaves out runs without a task, operations that did not open one, and failed ones" do
    bare = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: @task)
    operation(bare, 1, key: "a")
    operation(nil, 2, key: "b")
    operation(run, 3, key: "c", operation: "merge")
    operation(run, 4, key: "d", state: "failed")

    migrate

    assert_equal 0, ExternalResource.count
  end

  test "running it again adds nothing, and keeps a link a trigger already made" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: @task)
    operation(run, 12, key: "k1")
    identity = PullRequests::EventPipeline.external_resource(@repository, 12, nil)
    ExternalResource.create!(board_task: @task, kind: ExternalResource::PULL_REQUEST, provider: identity["provider"],
                             instance: identity["instance"], external_id: identity["external_id"], data: { "binding_id" => 1 })

    migrate
    migrate

    assert_equal 1, @task.external_resources.count
    assert_equal({ "binding_id" => 1 }, @task.external_resources.sole.data)
  end
end
