# frozen_string_literal: true

require "test_helper"

# Request-level authorization for the company's shared pages (Web::Company::PagesPolicy):
# every member who is the company's own, never an agency's person.
class Web::Company::PagesAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_company_authz_personas
    project = create(:project, company: @company, owner: @owner, interactive_pages_enabled: true)
    @page = create(:page, :published, project: project, shared_with_company: true)

    enable_agencies!
    agency = create(:agency)
    AgencyAttachment.start!(agency: agency, company: @company, source: "operator")
    @authz_users[:agency] = create(:agency_membership, :all_clients, agency: agency, client_role: "admin",
                                                                     user: create(:user, :onboarding_completed, password: AuthHelper::TEST_PASSWORD)).user
  end

  teardown { teardown_authz }

  test "the company's own people list and open its shared pages; an agency's person does not" do
    members = %i[owner admin collaborator viewer stranger].index_with { :allowed_read }

    assert_role_matrix(members.merge(foreign_admin: :allowed_read, agency: :denied), transport: :web) do
      get company_pages_path
    end
    assert_role_matrix(members.merge(foreign_admin: :not_found, agency: :denied), transport: :web, allowed_status: :redirect) do
      get open_company_page_path(@page)
    end
  end

  test "the sidebar leaves Pages out for an agency's person" do
    sign_in_as(user_for(:agency))
    get company_projects_path

    assert_equal false, inertia.props.dig(:settings, :companyPages) # rubocop:disable Minitest/RefuteFalse
  end
end
