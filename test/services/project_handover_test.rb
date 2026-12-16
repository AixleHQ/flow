# frozen_string_literal: true

require "test_helper"

class ProjectHandoverTest < ActiveSupport::TestCase
  # heir_ids mirrors CompanyMembership.heir_for, so the dialog preselects the
  # member the revocation would pick: never a soft-deleted admin.
  test "heir_ids leaves out soft-deleted admins and keeps heir_for's order" do
    company = create(:company)
    deleted_admin = create(:user, :admin, company: company)
    deleted_admin.company_memberships.sole.update!(accepted_at: 3.days.ago)
    older_admin = create(:user, :admin, company: company)
    older_admin.company_memberships.sole.update!(accepted_at: 2.days.ago)
    newer_owner = create(:user, :owner, company: company)
    newer_owner.company_memberships.sole.update!(accepted_at: 1.day.ago)
    create(:user, :employee, company: company)
    deleted_admin.soft_delete!

    assert_equal [ older_admin.id, newer_owner.id ], ProjectHandover.for_company(company)[:heir_ids]
  end

  test "heir_ids leaves out a partner agency's admin, as heir_for does" do
    company = create(:company)
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: company)
    consultant = create(:agency_membership, :all_clients, agency: agency, client_role: "admin").user
    Agencies::AccessSync.for_agency(agency)
    CompanyMembership.find_by!(user: consultant, company: company).update!(accepted_at: 3.days.ago)
    admin = create(:user, :admin, company: company)

    assert_equal [ admin.id ], ProjectHandover.for_company(company)[:heir_ids]
    assert_equal admin, CompanyMembership.heir_for(company, excluding_user: create(:user)).user
  end
end
