# frozen_string_literal: true

require "test_helper"

class Web::Company::PagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    owner = create(:user, :employee, company: @company)
    @project = create(:project, company: @company, owner: owner, interactive_pages_enabled: true, name: "Factory")
    @page = create(:page, :published, project: @project, title: "Factory report", brief: "This week",
                                      shared_with_company: true)
    Bullet.enable = false
    sign_in_as(@user)
  end

  teardown { Bullet.enable = true }

  test "index lists the pages the company's projects share, to a member of none of those projects" do
    create(:page, :published, project: @project, title: "Kept in the project")
    archived = create(:project, company: @company, owner: @project.owner, state: :archived, interactive_pages_enabled: true)
    create(:page, :published, project: archived, title: "In an archived project", shared_with_company: true)
    create(:page, :published, title: "Another company's", shared_with_company: true)
    expired = create(:page, :published, :expired, project: @project, title: "Last month", shared_with_company: true)
    expired.update_columns(updated_at: 1.day.ago)

    get company_pages_path

    assert_inertia_page "Company/Pages/Index"
    assert_inertia_props do |props|
      assert_equal [ "Factory report", "Last month" ], props[:pages].pluck(:title)
      assert_equal [ "Factory", "This week", nil ], props[:pages].first.values_at(:projectName, :brief, :unavailableReason)
      assert_equal "Expired", props[:pages].second[:unavailableReason]
    end
    assert_not_includes response.body, @page.password
  end

  test "a page shared from a private project is listed under its owner's name, not its project's" do
    @project.owner.update!(name: "Kim Lee")
    @project.update!(visibility: "private")

    get company_pages_path

    assert_inertia_props { |props| assert_equal [ "Private project · Kim Lee" ], props[:pages].pluck(:projectName) }
  end

  test "opening a page sends the member on to a freshly signed address of its canvas" do
    get open_company_page_path(@page)

    assert_response :redirect
    assert_match %r{\Ahttps://#{@page.public_id}-c\.pages\.test/v/1/[^/]+/index\.html\z}, response.location
  end

  test "a page that cannot be opened sends the member back to the list with the reason" do
    @page.update!(state: "off")

    get open_company_page_path(@page)

    assert_redirected_to company_pages_path
    assert_equal "Factory report: Disabled", flash[:alert]
  end

  test "a page the company does not share, or whose project is archived, is not found" do
    get open_company_page_path(create(:page, :published, project: @project))
    assert_response :not_found

    @project.update!(state: :archived)
    get open_company_page_path(@page)
    assert_response :not_found
  end

  test "the sidebar offers Pages where a pages domain is configured" do
    get company_pages_path
    assert inertia.props.dig(:settings, :companyPages)

    Settings.pages.stubs(:domain).returns("")
    get company_projects_path
    assert_equal false, inertia.props.dig(:settings, :companyPages) # rubocop:disable Minitest/RefuteFalse
  end
end
