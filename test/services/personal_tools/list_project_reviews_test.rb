# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class ListProjectReviewsTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @company = @user.companies.first
      @project = create(:project, owner: @user, company: @company)
      @page = create(:page, :published, project: @project, title: "Launch plan")
    end

    def list(**params)
      JSON.parse(ListProjectReviews.new(params: { project_id: @project.id, **params }, user: @user).execute[:stdout])["reviews"]
    end

    test "lists every review newest first, each with its feedback as Markdown" do
      older = create(:page_review, page: @page, state: "completed", verdict: "approved", created_at: 2.days.ago)
      newer = create(:page_review, page: @page)
      create(:page_review_submission, page_review: newer, reviewer_name: "Pat", verdict: "needs_changes")

      rows = list

      assert_equal [ newer.id, older.id ], rows.pluck("review_id")
      assert_includes rows.first["feedback"], "## Pat (visitor, name not verified): needs changes"
      assert_equal "approved", rows.last["verdict"]
    end

    test "filters by state and caps the count" do
      create(:page_review, page: @page, state: "completed", created_at: 1.day.ago)
      open = create(:page_review, page: @page)

      assert_equal [ open.id ], list(state: "open").pluck("review_id")
      assert_equal 1, list(limit: 1).size
    end
  end
end
