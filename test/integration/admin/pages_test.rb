# frozen_string_literal: true

require "test_helper"

# Operators take any page off the pages domain (docs/design/interactive-pages.md §6.4).
class Admin::PagesTest < ActionDispatch::IntegrationTest
  setup do
    company = create(:company)
    @admin = create(:user, :super_admin, :onboarding_completed, company: company, password: AuthHelper::TEST_PASSWORD)
    owner = create(:user, company: company)
    project = create(:project, company: company, owner: owner)
    @session = create(:terminal_session, :agent_session, :running, user: owner, project: project, mode: "interactive")
    @page = create(:page, :published, project: project, chat_enabled: true, current_session: @session)
    sign_in_as(@admin)
  end

  test "a takedown stops serving the page, stops its agent and is audited; a restore undoes it" do
    post take_down_admin_page_path(@page), params: { reason: "Phishing" }

    assert_redirected_to admin_page_path(@page)
    @page.reload
    assert_equal "Phishing", @page.taken_down_reason
    assert_not @page.served?
    assert_nil @page.current_session
    assert_equal "finished", @session.reload.state
    assert_equal "#{@admin.email} took page #{@page.public_id} down: Phishing",
                 Audit.find_by!(auditable: @page, action: "page_taken_down").comment

    post restore_admin_page_path(@page)

    assert @page.reload.served?
    assert Audit.exists?(auditable: @page, action: "page_restored")
  end

  test "the list and a page's screen render" do
    get admin_pages_path
    assert_response :success

    get admin_page_path(@page)
    assert_response :success
    assert_not_includes response.body, @page.password
  end
end
