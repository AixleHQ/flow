# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class ListMyReviewsTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @company = @user.companies.first
      @project = create(:project, owner: @user, company: @company)
    end

    def list(**params)
      JSON.parse(ListMyReviews.new(params: params, user: @user).execute[:stdout])["reviews"]
    end

    test "lists the open reviews in the user's projects that they have not reviewed yet" do
      board = create(:board, project: @project)
      task = create(:board_task, board: board, board_column: create(:board_column, board: board))
      waiting = create(:page_review, page: create(:page, :published, project: @project, title: "Launch plan"),
                                     board_task: task, note: "Check Q3")
      reviewed = create(:page_review, page: create(:page, :published, project: @project))
      create(:page_review_submission, page_review: reviewed, user: @user, verified: true)
      create(:page_review, page: create(:page, :published, project: @project), state: "completed")
      create(:page_review, page: create(:page, :published))

      rows = list

      assert_equal [ waiting.id ], rows.pluck("review_id")
      assert_equal [ "Launch plan", waiting.page.url, "Check Q3", task.number, "open" ],
                   rows.first.values_at("page_title", "url", "note", "task_number", "state")
      assert_not rows.first.key?("feedback")
    end

    test "one project only, when named" do
      other = create(:project, owner: @user, company: @company)
      create(:page_review, page: create(:page, :published, project: @project))
      in_other = create(:page_review, page: create(:page, :published, project: other))

      assert_equal [ in_other.id ], list(project_id: other.id).pluck("review_id")
    end
  end
end
