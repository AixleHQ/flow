# frozen_string_literal: true

require "test_helper"

class ExternalResourceTest < ActiveSupport::TestCase
  test "listed_pull_requests keeps pull request links that know their repository and number" do
    company = create(:company)
    board = create(:board, project: create(:project, company: company, owner: create(:user, company: company)))
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    old = task.external_resources.create!(kind: ExternalResource::PULL_REQUEST, provider: "github", instance: "github.com",
                                          external_id: "acme/old#1", data: { "key" => "acme/old#1" })
    full = task.external_resources.create!(kind: ExternalResource::PULL_REQUEST, provider: "github", instance: "github.com",
                                           external_id: "acme/api#2",
                                           data: { "repository" => "acme/api", "number" => "2" })
    task.external_resources.create!(kind: ExternalResource::TRACKER_ISSUE, provider: "github", instance: "github.com",
                                    external_id: "9", data: { "repository" => "acme/api", "number" => "9" })

    assert_equal [ full ], task.external_resources.listed_pull_requests.to_a
    assert_not_includes task.external_resources.listed_pull_requests, old
  end
end
