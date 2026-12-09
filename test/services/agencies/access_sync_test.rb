# frozen_string_literal: true

require "test_helper"

class Agencies::AccessSyncTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include ActionMailer::TestHelper

  setup do
    @agency = create(:agency)
    @alpha = create(:company)
    @beta = create(:company)
    [ @alpha, @beta ].each { |company| create(:agency_attachment, agency: @agency, company: company) }
    @consultant = create(:user, name: "Cora")
  end

  def row(user, company) = CompanyMembership.find_by(user: user, company: company)

  test "a person given every client works in each of them with the role the agency chose" do
    create(:agency_membership, :all_clients, agency: @agency, user: @consultant, client_role: "admin")

    [ @alpha, @beta ].each do |company|
      membership = row(@consultant, company)
      assert membership.active?
      assert_equal @agency.id, membership.agency_id
      assert_equal "admin", membership.role
      assert membership.onboarding_completed?
    end
  end

  test "a person given one client works only there, and a client added later reaches only people given every client" do
    staff = create(:agency_membership, agency: @agency, user: @consultant)
    staff.assign_clients!([ @alpha.id ])
    everyone = create(:agency_membership, :all_clients, agency: @agency)

    gamma = create(:company)
    AgencyAttachment.start!(agency: @agency, company: gamma, source: "operator")

    assert row(@consultant, @alpha).active?
    assert_nil row(@consultant, @beta)
    assert_nil row(@consultant, gamma)
    assert row(everyone.user, gamma).active?
  end

  test "running again changes nothing" do
    create(:agency_membership, :all_clients, agency: @agency, user: @consultant)
    before = CompanyMembership.where(agency: @agency).pluck(:id, :state, :updated_at)

    sync = Agencies::AccessSync.for_agency(@agency)

    assert_equal before, CompanyMembership.where(agency: @agency).pluck(:id, :state, :updated_at)
    assert_empty sync.added
    assert_empty sync.removed
  end

  test "a person taken off the staff, or a client released, loses the access" do
    staff = create(:agency_membership, :all_clients, agency: @agency, user: @consultant)
    @agency.attachments.live.find_by(company: @beta).end!(reason: "released_by_agency")

    assert row(@consultant, @alpha).active?
    assert row(@consultant, @beta).revoked?

    staff.revoke!

    assert row(@consultant, @alpha).revoked?
  end

  test "suspending the agency revokes its people everywhere and reactivating gives the access back" do
    create(:agency_membership, :all_clients, agency: @agency, user: @consultant, client_role: "viewer")

    @agency.suspend!
    assert(CompanyMembership.where(agency: @agency).all?(&:revoked?))

    @agency.reactivate!
    assert row(@consultant, @alpha).active?
    assert_equal "viewer", row(@consultant, @alpha).role
  end

  test "a direct member keeps their own row, and gets the agency's access once theirs ends" do
    direct = create(:company_membership, user: @consultant, company: @alpha, role: "employee")
    create(:agency_membership, :all_clients, agency: @agency, user: @consultant, client_role: "admin")

    assert_nil direct.reload.agency_id
    assert_equal "employee", direct.role

    direct.aasm(:state).fire!(:revoke)

    direct.reload
    assert direct.active?
    assert_equal @agency.id, direct.agency_id
    assert_equal "admin", direct.role
  end

  test "the client's admins hear who joined and who left, and the person hears which clients they were given" do
    admin = create(:user, company: @alpha, membership_role: "admin")

    perform_enqueued_jobs(only: Notifications::FanOutJob) do
      create(:agency_membership, agency: @agency, user: @consultant).assign_clients!([ @alpha.id ])
    end

    item = Notification.where(user: admin).sole
    assert_equal "#{@agency.name}: Cora joined", item.kind_definition.title(item).pluck(:text).join
    assert_enqueued_email_with AgencyMailer, :clients_given, args: [ @agency.id, @consultant.id, [ @alpha.id ] ]
  end
end
