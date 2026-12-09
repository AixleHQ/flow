# frozen_string_literal: true

require "test_helper"

class PageReviewTest < ActiveSupport::TestCase
  setup do
    @page = create(:page, :published)
  end

  test "a page has at most one open review" do
    create(:page_review, page: @page, state: "completed")
    create(:page_review, page: @page)

    assert_raises(ActiveRecord::RecordNotUnique) { create(:page_review, page: @page) }
  end

  test "it knows who reviewed it and where its feedback goes in the workspace" do
    review = create(:page_review, page: @page)
    member = @page.project.owner
    create(:page_review_submission, page_review: review, user: member, verified: true)

    assert review.reviewed_by?(member)
    assert_not review.reviewed_by?(create(:user))
    assert_equal "/workspace/pages/#{@page.public_id}/reviews", review.feedback_dir
  end
end
