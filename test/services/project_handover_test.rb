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

  test "for_companies answers each company on its own: its projects, candidates and heirs" do
    leaver = create(:user, name: "Leaver")
    first = create(:company)
    second = create(:company)
    untouched = create(:company)
    [ first, second, untouched ].each do |company|
      create(:company_membership, :admin, user: leaver, company: company, accepted_at: 3.days.ago)
    end

    colleague = create(:user, :employee, company: first, name: "Colleague")
    create(:project, company: first, owner: leaver, name: "Beta")
    alpha = create(:project, company: first, owner: leaver, name: "Alpha")
    create(:project, company: first, owner: leaver, name: "Secret", visibility: "private")
    create(:project, company: first, owner: leaver, name: "Owners only", visibility: "company_owners")
    create(:project, company: first, owner: colleague, name: "Not theirs")
    gamma = create(:project, company: second, owner: leaver, name: "Gamma")

    create(:user, :viewer, company: first)
    create(:user, :employee, company: first).soft_delete!
    newer_owner = create(:user, :owner, company: second, name: "Newer owner")
    newer_owner.company_memberships.sole.update!(accepted_at: 1.day.ago)
    older_admin = create(:user, :admin, company: second, name: "Older admin")
    older_admin.company_memberships.sole.update!(accepted_at: 2.days.ago)

    handovers = ProjectHandover.for_companies([ first.id, second.id, untouched.id ], owner: leaver)

    assert_equal [ first.id, second.id, untouched.id ], handovers.keys
    assert_equal %w[Alpha Beta], handovers[first.id][:projects].pluck(:name)
    assert_equal({ id: alpha.id, name: "Alpha", owner_id: leaver.id }, handovers[first.id][:projects].first)
    assert_equal [ gamma.id ], handovers[second.id][:projects].pluck(:id)
    assert_empty handovers[untouched.id][:projects]

    assert_equal [ colleague.id, leaver.id ], handovers[first.id][:candidates].pluck(:id)
    assert_equal [ false, true ], handovers[first.id][:candidates].pluck(:company_admin)
    assert_equal [ leaver.id, newer_owner.id, older_admin.id ], handovers[second.id][:candidates].pluck(:id)

    assert_equal [ leaver.id ], handovers[first.id][:heir_ids]
    assert_equal [ leaver.id, older_admin.id, newer_owner.id ], handovers[second.id][:heir_ids]
    assert_equal [ leaver.id ], handovers[untouched.id][:heir_ids]
  end
end
