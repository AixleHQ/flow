# frozen_string_literal: true

require "test_helper"

class Admin::AgenciesTest < ActionDispatch::IntegrationTest
  setup do
    enable_agencies!
    @operator = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(@operator)
  end

  test "an operator creates an agency, attaches a workspace and moves it to another agency" do
    post admin_agencies_path, params: { agency: { name: "Northwind Partners", contact_email: "ops@northwind.example" } }
    agency = Agency.find_by!(name: "Northwind Partners")
    assert_redirected_to admin_agency_path(agency)
    assert_equal @operator, agency.created_by

    company = create(:company, name: "Contoso")
    post attach_admin_agency_path(agency), params: { company_id: company.id }
    assert agency.client?(company)

    get admin_agency_path(agency)
    assert_response :success
    assert_includes response.body, "Contoso"

    other = create(:agency)
    post attach_admin_agency_path(other), params: { company_id: company.id }
    assert other.client?(company)
    assert_equal "moved", agency.attachments.sole.ended_reason
  end

  test "the staff table says which clients each person works in" do
    agency = create(:agency)
    company = create(:company)
    AgencyAttachment.start!(agency: agency, company: company, source: "operator")
    create(:agency_membership, :all_clients, agency: agency)
    chosen = create(:agency_membership, agency: agency)
    chosen.assign_clients!([ company.id ])

    get admin_agency_path(agency)

    assert_response :success
    assert_select "#agency-staff-heading ~ table td", text: "All, including future ones"
    assert_select "#agency-staff-heading ~ table td", text: "1"
  end

  test "suspending takes the agency's people out and reactivating lets them back" do
    agency = create(:agency)
    company = create(:company)
    AgencyAttachment.start!(agency: agency, company: company, source: "operator")
    person = create(:agency_membership, :all_clients, agency: agency).user

    post suspend_admin_agency_path(agency)
    assert CompanyMembership.find_by!(user: person, company: company).revoked?

    post reactivate_admin_agency_path(agency)
    assert CompanyMembership.find_by!(user: person, company: company).active?
  end

  test "an operator takes one person out of one client, and the next sync keeps them out" do
    agency = create(:agency)
    alpha = create(:company)
    beta = create(:company)
    [ alpha, beta ].each { |company| AgencyAttachment.start!(agency: agency, company: company, source: "operator") }
    staff = create(:agency_membership, :all_clients, agency: agency)
    row = CompanyMembership.find_by!(user: staff.user, company: alpha)

    post revoke_row_admin_agency_path(agency), params: { company_membership_id: row.id }
    Agencies::AccessSync.for_agency(agency)

    assert row.reload.revoked?
    assert CompanyMembership.find_by!(user: staff.user, company: beta).active?
    assert_not staff.reload.all_clients?
  end

  test "an accepted request for a paying workspace waits in the queue until an operator approves it" do
    agency = create(:agency)
    company = create(:company, :subscribed)
    request = create(:agency_client_request, agency: agency, company: company)
    request.accept!(by: create(:user, :admin, company: company))

    get admin_agency_client_requests_path
    assert_response :success

    post approve_admin_agency_client_request_path(request)

    assert_redirected_to admin_agency_client_request_path(request)
    assert agency.client?(company)
  end

  test "agencies are not there while the flag is off" do
    FeatureFlag.find_by!(key: "agencies").update!(enabled: false)
    Current.feature_snapshot = nil

    get admin_agencies_path

    assert_response :not_found
  end
end
