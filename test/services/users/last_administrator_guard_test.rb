# frozen_string_literal: true

require "test_helper"

module Users
  class LastAdministratorGuardTest < ActiveSupport::TestCase
    setup do
      @company = create(:company, name: "Acme Widgets")
    end

    test "an employee can always be removed" do
      employee = create(:user, :employee, company: @company)

      assert_nil LastAdministratorGuard.refusal_for(employee, verb: "delete")
    end

    test "an owner with another live owner can be removed" do
      owner = create(:user, :owner, company: @company)
      create(:user, :owner, company: @company)

      assert_nil LastAdministratorGuard.refusal_for(owner, verb: "delete")
    end

    test "the only owner is refused even with admins left, naming the verb, the user and the company" do
      owner = create(:user, :owner, company: @company)
      create(:user, :admin, company: @company)

      assert_equal "Cannot delete #{owner.email}: they are the only owner of \"Acme Widgets\". " \
                   "Make another member an owner first.",
                   LastAdministratorGuard.refusal_for(owner, verb: "delete")
      assert_match(/\ACannot permanently delete /, LastAdministratorGuard.refusal_for(owner, verb: "permanently delete"))
    end

    test "the only admin is refused" do
      admin = create(:user, :admin, company: @company)
      create(:user, :employee, company: @company)

      assert_equal "Cannot delete #{admin.email}: they are the only admin of \"Acme Widgets\". " \
                   "Appoint another admin first.",
                   LastAdministratorGuard.refusal_for(admin, verb: "delete")
    end

    test "a soft-deleted co-owner or co-admin does not count" do
      owner = create(:user, :owner, company: @company)
      create(:user, :admin, company: @company)
      create(:user, :owner, company: @company).soft_delete!

      assert_match "only owner of", LastAdministratorGuard.refusal_for(owner, verb: "delete")

      solo_company = create(:company)
      admin = create(:user, :admin, company: solo_company)
      create(:user, :admin, company: solo_company).soft_delete!

      assert_match "only admin of", LastAdministratorGuard.refusal_for(admin, verb: "delete")
    end

    test "a soft-deleted owner or admin can be removed while a soft-deleted peer remains" do
      %i[owner admin].each do |role|
        users = create_list(:user, 2, role, company: create(:company))
        users.each(&:soft_delete!)

        assert_nil LastAdministratorGuard.refusal_for(users.first, verb: "permanently delete"), role
      end
    end

    test "a soft-deleted only owner is still refused" do
      owner = create(:user, :owner, company: @company)
      create(:user, :admin, company: @company)
      owner.soft_delete!

      assert_match "only owner of", LastAdministratorGuard.refusal_for(owner, verb: "permanently delete")
    end

    test "a suspended or invited co-owner does not count" do
      owner = create(:user, :owner, company: @company)
      create(:company_membership, :owner, :suspended, company: @company)
      create(:company_membership, :owner, :invited, company: @company)
      create(:user, :admin, company: @company)

      assert_match "only owner of", LastAdministratorGuard.refusal_for(owner, verb: "delete")
    end

    test "a partner agency's admin role in a client company is not checked" do
      agency = create(:agency)
      create(:agency_attachment, agency: agency, company: @company)
      consultant = create(:agency_membership, :all_clients, agency: agency, client_role: "admin").user
      Agencies::AccessSync.for_agency(agency)
      assert CompanyMembership.find_by!(user: consultant, company: @company).delegated?

      assert_nil LastAdministratorGuard.refusal_for(consultant, verb: "delete")
    end

    test "checks every company the user administers" do
      create(:company_membership, :owner, company: @company)
      admin = create(:user, :admin, company: @company)
      other = create(:company, name: "Other Co")
      create(:company_membership, :admin, user: admin, company: other)

      assert_match "only admin of \"Other Co\"", LastAdministratorGuard.refusal_for(admin, verb: "delete")
    end
  end
end
