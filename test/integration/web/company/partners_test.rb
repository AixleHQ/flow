# frozen_string_literal: true

require "test_helper"

class Web::Company::PartnersTest < ActionDispatch::IntegrationTest
  setup do
    enable_agencies!
    @company = create(:company, :trialing, name: "Contoso")
    @client_admin = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @agency = create(:agency, name: "Northwind Partners")
  end

  test "the client's admin accepts an agency's request and sees the partner and its people" do
    request = create(:agency_client_request, agency: @agency, company: @company, email: @client_admin.email)
    consultant = create(:agency_membership, :all_clients, agency: @agency, user: create(:user, name: "Cora")).user
    sign_in_as(@client_admin)

    post accept_company_agency_request_path(request)

    assert_redirected_to company_settings_partner_path
    assert @agency.client?(@company)

    get company_settings_partner_path
    assert_inertia_page "Company/Settings/PartnerPage"
    partner = inertia.props[:partner]
    assert_equal "Northwind Partners", partner[:agencyName]
    assert_includes partner[:people].pluck(:name), consultant.name
  end

  test "an agency's admin inside the client can neither answer a request nor remove the agency's people" do
    AgencyAttachment.start!(agency: @agency, company: @company, source: "operator")
    agency_admin = create(:agency_membership, :all_clients, agency: @agency, client_role: "admin",
                                                            user: create(:user, password: AuthHelper::TEST_PASSWORD)).user
    request = create(:agency_client_request, agency: create(:agency), company: create(:company))
    sign_in_as(agency_admin)

    post accept_company_agency_request_path(request)
    assert_equal "pending", request.reload.state

    delete company_member_path(agency_admin)
    assert CompanyMembership.find_by!(user: agency_admin, company: @company).active?
  end

  test "the browser hears agencies are on only where we host, whatever the flag says" do
    sign_in_as(@client_admin)
    get company_settings_path
    assert inertia.props.dig(:settings, :agencies)

    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))
    get company_settings_path
    assert_not inertia.props.dig(:settings, :agencies)
    get company_settings_partner_path
    assert_response :not_found
  end

  test "a direct admin cannot remove an agency's person from the members list" do
    AgencyAttachment.start!(agency: @agency, company: @company, source: "operator")
    consultant = create(:agency_membership, :all_clients, agency: @agency).user
    sign_in_as(@client_admin)

    delete company_member_path(consultant)

    assert CompanyMembership.find_by!(user: consultant, company: @company).active?
  end
end
