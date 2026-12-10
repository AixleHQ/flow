# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261210152707_backfill_company_owners")

class BackfillCompanyOwnersTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
  end

  def migrate
    BackfillCompanyOwners.new.tap { |m| m.suppress_messages { m.up } }
  end

  def admin(accepted_at:, company: @company, **attrs)
    create(:company_membership, :admin, user: create(:user), company: company, accepted_at: accepted_at, **attrs)
  end

  test "the earliest active admin of its own becomes the owner, and nobody else" do
    later = admin(accepted_at: 1.day.ago)
    earliest = admin(accepted_at: 10.days.ago)
    admin(accepted_at: 20.days.ago, state: "suspended")
    employee = create(:company_membership, user: create(:user), company: @company, accepted_at: 30.days.ago)

    migrate

    assert_equal %w[owner admin employee], [ earliest, later, employee ].map { |m| m.reload.role.to_s }
  end

  test "an admin who never accepted comes first, then the lowest id breaks a tie" do
    accepted = admin(accepted_at: 10.days.ago)
    never = admin(accepted_at: nil)
    tied_at = 3.days.ago
    other_company = create(:company)
    first_tied = admin(accepted_at: tied_at, company: other_company)
    second_tied = admin(accepted_at: tied_at, company: other_company)

    migrate

    assert never.reload.owner?
    assert_not accepted.reload.owner?
    assert first_tied.reload.owner?
    assert_not second_tied.reload.owner?
  end

  test "every admin at the company's own domain becomes an owner too, and nobody else at it" do
    @company.update!(email_domain: "northwind.example")
    earliest = admin(accepted_at: 30.days.ago)
    at_domain = create(:company_membership, :admin, user: create(:user, email: "ann@northwind.example"),
                                                    company: @company, accepted_at: 2.days.ago)
    at_domain_upper = create(:company_membership, :admin, user: create(:user, email: "bob@northwind.example"),
                                                          company: @company, accepted_at: 1.day.ago)
    at_domain_upper.user.update_columns(email: "bob@NorthWind.Example")
    employee = create(:company_membership, user: create(:user, email: "cy@northwind.example"),
                                           company: @company, accepted_at: 40.days.ago)
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @company)
    consultant = create(:agency_membership, :all_clients, agency: agency, client_role: "admin",
                                            user: create(:user, email: "dee@northwind.example")).user
    Agencies::AccessSync.for_agency(agency)
    delegated = CompanyMembership.find_by!(user: consultant, company: @company)

    migrate

    assert_equal %w[owner owner owner employee admin],
                 [ earliest, at_domain, at_domain_upper, employee, delegated ].map { |m| m.reload.role.to_s }
  end

  test "a partner agency's admin is never made the owner" do
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @company)
    consultant = create(:agency_membership, :all_clients, agency: agency, client_role: "admin").user
    Agencies::AccessSync.for_agency(agency)
    delegated = CompanyMembership.find_by!(user: consultant, company: @company)
    delegated.update_columns(accepted_at: 30.days.ago)
    own = admin(accepted_at: 1.day.ago)

    migrate

    assert_equal "admin", delegated.reload.role
    assert own.reload.owner?
  end

  test "a company that already has an owner is left alone, so a second run changes nothing" do
    owner = create(:company_membership, :owner, user: create(:user), company: @company, accepted_at: 1.day.ago)
    older_admin = admin(accepted_at: 10.days.ago)

    migrate
    migrate

    assert owner.reload.owner?
    assert_equal "admin", older_admin.reload.role
  end
end
