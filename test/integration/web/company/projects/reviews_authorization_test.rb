# frozen_string_literal: true

require "test_helper"

# Request-level authorization for reviews (Web::Company::Projects::ReviewsPolicy).
class Web::Company::Projects::ReviewsAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @review = create(:page_review, page: create(:page, :published, project: @project))
  end

  teardown { teardown_authz }

  test "index and show are project reads, which lead to the page" do
    assert_role_matrix(project_read_expectations, transport: :web, allowed_status: :redirect) do
      get company_project_reviews_path(@project)
    end
    assert_role_matrix(project_read_expectations, transport: :web, allowed_status: :redirect) do
      get company_project_review_path(@project, @review)
    end
  end

  test "accepting a visitor's verdict is a project write" do
    assert_project_write do
      review = create(:page_review, :gated, page: create(:page, :published, project: @project))
      visitor = create(:page_review_submission, page_review: review, verified: false, verdict: "needs_changes")
      post accept_company_project_review_path(@project, review), params: { submission_id: visitor.id }
    end
  end

  test "submitting a review is a project write" do
    assert_project_write do
      post submit_company_project_review_path(@project, @review), params: { verdict: "none", note: "Looks fine" }
    end
  end
end
