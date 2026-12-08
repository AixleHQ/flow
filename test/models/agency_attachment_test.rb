# frozen_string_literal: true

require "test_helper"

class AgencyAttachmentTest < ActiveSupport::TestCase
  setup do
    @agency = create(:agency)
    @company = create(:company)
  end

  test "a workspace belongs to one agency at a time" do
    AgencyAttachment.start!(agency: @agency, company: @company, source: "operator")

    second = AgencyAttachment.new(agency: create(:agency), company: @company, starts_at: Time.current, source: "operator")

    assert_not second.valid?
    assert_includes second.errors[:company], "is already attached to an agency"
  end

  test "a move ends one span and starts the next at the same instant, and the people follow" do
    first_person = create(:agency_membership, :all_clients, agency: @agency).user
    other = create(:agency)
    second_person = create(:agency_membership, :all_clients, agency: other).user
    previous = AgencyAttachment.start!(agency: @agency, company: @company, source: "operator")
    operator = create(:user, :super_admin)

    current = AgencyAttachment.move!(@company, to: other, by: operator)

    previous.reload
    assert_equal "moved", previous.ended_reason
    assert_equal previous.ends_at, current.starts_at
    assert_equal operator, current.approved_by
    assert CompanyMembership.find_by(user: first_person, company: @company).revoked?
    assert CompanyMembership.find_by(user: second_person, company: @company).active?
  end

  test "an agency that is not active, or a workspace that is an agency's own, takes no attachment" do
    suspended = create(:agency, :suspended)
    attachment = AgencyAttachment.new(agency: suspended, company: @company, starts_at: Time.current, source: "operator")
    assert_not attachment.valid?
    assert_includes attachment.errors[:agency], "is not active"

    AgencyOwnWorkspace.create!(agency: @agency, company: @company)
    own = AgencyAttachment.new(agency: @agency, company: @company, starts_at: Time.current, source: "operator")
    assert_not own.valid?
    assert_includes own.errors[:company], "is an agency's own workspace"
  end

  test "a span never starts before the previous one ended" do
    attachment = AgencyAttachment.start!(agency: @agency, company: @company, source: "operator")
    attachment.end!(reason: "ended_by_operator")

    early = AgencyAttachment.new(agency: @agency, company: @company, starts_at: 1.hour.ago, source: "operator")

    assert_not early.valid?
    assert_includes early.errors[:starts_at], "is before the previous attachment ended"
  end

  test "terminating an agency ends its attachments, withdraws its requests and its access" do
    person = create(:agency_membership, :all_clients, agency: @agency).user
    AgencyAttachment.start!(agency: @agency, company: @company, source: "operator")
    request = create(:agency_client_request, agency: @agency, company: create(:company))

    @agency.terminate!(by: create(:user, :super_admin))

    assert_equal "agency_terminated", @agency.attachments.sole.ended_reason
    assert_equal "withdrawn", request.reload.state
    assert CompanyMembership.find_by(user: person, company: @company).revoked?
    assert_raises(ActiveRecord::RecordInvalid) { @agency.reactivate! }
  end
end
