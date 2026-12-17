# frozen_string_literal: true

require "test_helper"

class FlowLinksTest < ActiveSupport::TestCase
  test "each link is the screen's address under the company's slug, on the app's own domain" do
    company = create(:company)
    owner = create(:user, company: company)
    project = create(:project, company: company, owner: owner)
    page = create(:page, :published, project: project)
    review = create(:page_review, page: page)
    board = create(:board, project: project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    run = create(:workflow_run, workflow: create(:workflow, scope: project), project: project, user: owner)
    base = "#{Settings.protocol}://#{Settings.domain}/company/#{project.company.slug}/projects/#{project.id}"

    assert_equal [ "#{base}/pages/#{page.id}", "#{base}/reviews/#{review.id}", "#{base}/tasks/#{task.number}",
                   "#{base}/workflow_runs/#{run.id}" ],
                 [ FlowLinks.page(page), FlowLinks.review(review), FlowLinks.task(task), FlowLinks.run(run) ]
  end
end
