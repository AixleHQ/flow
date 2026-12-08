# frozen_string_literal: true

require "test_helper"

# Request-level authorization for the Reviews screens (Web::Company::Projects::ReviewsPolicy).
class Web::Company::Projects::ReviewsAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @review = create(:page_review, page: create(:page, :published, project: @project))
  end

  teardown { teardown_authz }

  test "index and show are project reads" do
    assert_project_read { get company_project_reviews_path(@project) }
    assert_project_read { get company_project_review_path(@project, @review) }
  end

  test "submitting a review is a project write" do
    assert_project_write do
      post submit_company_project_review_path(@project, @review), params: { verdict: "none", note: "Looks fine" }
    end
  end
end
