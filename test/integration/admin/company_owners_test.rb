# frozen_string_literal: true

require "test_helper"

class Admin::CompanyOwnersTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company, name: "Northwind")
    @operator = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
    @owner = create(:user, :owner, company: @company, password: AuthHelper::TEST_PASSWORD)
    @admin = create(:user, :admin, company: @company)
  end

  def membership_of(user) = @company.company_memberships.find_by!(user: user)

  test "an operator makes an admin an owner, and the change is recorded against the membership" do
    sign_in_as(@operator)

    patch admin_company_owner_path(@company, membership_of(@admin))

    assert_redirected_to new_admin_company_invitation_path(@company)
    assert_equal "#{@admin.email} is now an owner of Northwind.", flash[:notice]
    assert membership_of(@admin).owner?
    action = OperatorAction.order(:id).last
    assert_equal [ "admin/company_owners#update", "CompanyMembership", membership_of(@admin).id.to_s ],
                 [ action.endpoint, action.subject_type, action.subject_id ]
    assert_equal %w[admin owner], action.record_changes["role"]
  end

  test "an operator makes an owner an admin again, but never the last one" do
    sign_in_as(@operator)

    delete admin_company_owner_path(@company, membership_of(@owner))

    assert_match(/last owner/, flash[:alert])
    assert membership_of(@owner).owner?

    patch admin_company_owner_path(@company, membership_of(@admin))
    delete admin_company_owner_path(@company, membership_of(@owner))

    assert_equal "#{@owner.email} is now an admin of Northwind, not an owner.", flash[:notice]
    assert_equal "admin", membership_of(@owner).role
  end

  test "a partner agency's person cannot be made an owner" do
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @company)
    consultant = create(:agency_membership, :all_clients, agency: agency, client_role: "admin").user
    Agencies::AccessSync.for_agency(agency)
    sign_in_as(@operator)

    patch admin_company_owner_path(@company, membership_of(consultant))

    assert_response :not_found
    assert_equal "admin", membership_of(consultant).role
  end

  test "only an operator reaches it" do
    sign_in_as(@owner)

    patch admin_company_owner_path(@company, membership_of(@admin))

    assert_redirected_to admin_login_path
    assert_equal "admin", membership_of(@admin).role
  end
end
