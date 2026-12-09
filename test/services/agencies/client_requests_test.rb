# frozen_string_literal: true

require "test_helper"

class Agencies::ClientRequestsTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  setup do
    @agency = create(:agency)
    @by = create(:agency_membership, :admin, agency: @agency).user
    @company = create(:company)
    @client_admin = create(:user, company: @company, membership_role: "admin")
  end

  def ask(email) = Agencies::ClientRequests.ask(agency: @agency, by: @by, email: email)

  test "asking reaches the workspaces the address administers, and answers the same for any address" do
    known = ask(@client_admin.email)
    unknown = ask("nobody@example.com")
    member = ask(create(:user, company: create(:company)).email)

    assert_equal [ known.message ], [ unknown.message, member.message ].uniq
    request = @agency.client_requests.where.not(company_id: nil).sole
    assert_equal @company, request.company
    assert_enqueued_email_with AgencyMailer, :request_received, args: [ request, @client_admin ]
    assert_equal %w[pending pending], @agency.client_requests.where(company_id: nil).pluck(:state)
    assert_enqueued_emails 1
  end

  test "a workspace with an open request, a partner already, or one that is an agency's own is not asked again" do
    ask(@client_admin.email)
    ask(@client_admin.email)
    assert_equal 1, @agency.client_requests.count

    attached = create(:company)
    attached_admin = create(:user, company: attached, membership_role: "admin")
    create(:agency_attachment, agency: create(:agency), company: attached)
    ask(attached_admin.email)

    own = create(:company)
    own_admin = create(:user, company: own, membership_role: "admin")
    AgencyOwnWorkspace.create!(agency: create(:agency), company: own)
    ask(own_admin.email)

    assert_equal [ @company.id ], @agency.client_requests.pluck(:company_id).compact
  end

  test "a proposal mails its link and needs a workspace name" do
    result = Agencies::ClientRequests.propose(agency: @agency, by: @by, email: "owner@fabrikam.example",
                                              workspace_name: "Fabrikam")
    assert result.ok?
    assert_enqueued_email_with AgencyMailer, :proposal, args: [ @agency.client_requests.sole ]

    blank = Agencies::ClientRequests.propose(agency: @agency, by: @by, email: "owner@fabrikam.example",
                                             workspace_name: " ")
    assert_not blank.ok?
    assert blank.errors.key?(:workspace_name)
  end
end
