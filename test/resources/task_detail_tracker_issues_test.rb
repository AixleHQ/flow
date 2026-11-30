# frozen_string_literal: true

require "test_helper"

class TaskDetailTrackerIssuesTest < ActiveSupport::TestCase
  test "the task detail names the tracker issues the task is linked to" do
    project = create(:project, company: (company = create(:company)), owner: create(:user, company: company))
    board = create(:board, project: project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    task.external_resources.create!(kind: ExternalResource::TRACKER_ISSUE, provider: "azure_devops",
                                    instance: "https://dev.azure.com/acme", external_id: "308",
                                    data: { "key" => "308", "url" => "https://dev.azure.com/acme/p/_workitems/edit/308" })

    issues = TaskDetailResource.new(task).to_h["trackerIssues"]

    assert_equal [ { "provider" => "azure_devops", "key" => "308", "url" => "https://dev.azure.com/acme/p/_workitems/edit/308" } ],
                 issues.map(&:stringify_keys)
  end

  test "the pull requests section skips links without a repository and number" do
    project = create(:project, company: (company = create(:company)), owner: create(:user, company: company))
    board = create(:board, project: project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    task.external_resources.create!(kind: ExternalResource::PULL_REQUEST, provider: "github", instance: "github.com",
                                    external_id: "acme/old#1", data: { "key" => "acme/old#1" })
    task.external_resources.create!(kind: ExternalResource::PULL_REQUEST, provider: "github", instance: "github.com",
                                    external_id: "acme/api#2",
                                    data: { "key" => "acme/api#2", "repository" => "acme/api", "number" => "2" })

    assert_equal [ "acme/api#2" ], TaskDetailResource.new(task).to_h["pullRequests"].map { |pr| pr.with_indifferent_access[:key] }
  end
end
