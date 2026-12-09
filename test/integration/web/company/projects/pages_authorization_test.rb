# frozen_string_literal: true

require "test_helper"

# Request-level authorization for the Pages section (Web::Company::Projects::PagesPolicy):
# viewers watch; members who can write in the project make pages, talk, and change any
# page's settings and password.
class Web::Company::Projects::PagesAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @project.update!(interactive_pages_enabled: true)
    @page = create(:page, :published, project: @project, chat_enabled: true,
                                      setup_step: create(:step, workflow: create(:workflow, scope: @project)))
  end

  teardown { teardown_authz }

  test "index and show are project reads" do
    assert_project_read { get company_project_pages_path(@project) }
    assert_project_read { get company_project_page_path(@project, @page) }
  end

  test "creating a page and writing in its chat are project writes" do
    assert_project_write { post company_project_pages_path(@project), params: { title: "Pricing" } }
    assert_project_write { post messages_company_project_page_path(@project, @page), params: { text: "Hello" } }
  end

  test "opening the live app is a project write" do
    session = create(:terminal_session, :agent_session, :running, state: "ready", user: @owner, project: @project)
    @page.update!(current_session: session, app_open: true)

    assert_project_write(allowed: :success) { post app_company_project_page_path(@project, @page) }
  end

  test "settings, chat and disabling are project writes" do
    assert_project_write { patch company_project_page_path(@project, @page), params: { title: "Renamed" } }
    assert_project_write { post chat_company_project_page_path(@project, @page), params: { enabled: "false" } }
    assert_project_write { delete company_project_page_path(@project, @page) }
  end

  test "the password is a project write" do
    assert_project_write(allowed: :success) { post password_company_project_page_path(@project, @page) }
  end
end
