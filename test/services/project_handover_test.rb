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
end
