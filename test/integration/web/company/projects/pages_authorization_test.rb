# frozen_string_literal: true

require "test_helper"

# Request-level authorization for the Pages section (Web::Company::Projects::PagesPolicy):
# viewers watch, members write messages, only the project's owner or a company admin
# changes a page's settings or sees its password.
class Web::Company::Projects::PagesAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  MANAGER_ONLY = {
    owner: :allowed_write, admin: :allowed_write, collaborator: :denied,
    viewer: :denied, stranger: :not_found, foreign_admin: :not_found
  }.freeze

  setup do
    setup_project_authz_personas
    @company.update!(interactive_pages_enabled: true)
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

  test "settings, chat and disabling are for the project's owner and company admins" do
    assert_role_matrix(MANAGER_ONLY, transport: :web) do
      patch company_project_page_path(@project, @page), params: { title: "Renamed" }
    end
    assert_role_matrix(MANAGER_ONLY, transport: :web) do
      post chat_company_project_page_path(@project, @page), params: { enabled: "false" }
    end
    assert_role_matrix(MANAGER_ONLY, transport: :web) { delete company_project_page_path(@project, @page) }
  end

  test "the password is for the project's owner and company admins" do
    assert_role_matrix(MANAGER_ONLY, transport: :web, allowed_status: :success) do
      post password_company_project_page_path(@project, @page)
    end
  end
end
