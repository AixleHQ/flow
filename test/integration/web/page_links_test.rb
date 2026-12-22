# frozen_string_literal: true

require "test_helper"

# /pages/<public id>, where the pages domain sends a visitor of a page that opens in Flow only.
class Web::PageLinksTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @owner = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @colleague = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner, interactive_pages_enabled: true)
    @page = create(:page, :published, project: @project, password_access: false)
  end

  test "a guest signs in and goes on to the page in its project" do
    get page_link_path(@page.public_id)
    assert_redirected_to login_path

    sign_in_as(@owner)
    assert_redirected_to page_link_path(@page.public_id)

    follow_redirect!
    assert_redirected_to company_project_page_path(@project, @page, company_slug: @company.slug)
  end

  test "a member of the company but not the project reads it only while it is shared with the company" do
    sign_in_as(@colleague)

    get page_link_path(@page.public_id)
    assert_response :not_found

    @page.update!(shared_with_company: true)
    get page_link_path(@page.public_id)
    assert_redirected_to open_company_page_path(@page, company_slug: @company.slug)
  end

  test "another company's member and an unknown id get the same answer" do
    stranger = create(:user, :admin, :onboarding_completed, company: create(:company), password: AuthHelper::TEST_PASSWORD)
    @page.update!(shared_with_company: true)
    sign_in_as(stranger)

    get page_link_path(@page.public_id)
    assert_response :not_found
    get page_link_path("nosuchpage00")
    assert_response :not_found
  end
end
