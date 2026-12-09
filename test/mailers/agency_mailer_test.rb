# frozen_string_literal: true

require "test_helper"

class AgencyMailerTest < ActionMailer::TestCase
  setup do
    @agency = create(:agency, name: "Northwind Partners")
    @admin = create(:agency_membership, :admin, agency: @agency).user
  end

  def link_token(email, path)
    CGI.unescape(email.html_part&.decoded.to_s.presence || email.body.decoded)[%r{/#{path}/([^\s"<]+)}, 1]
  end

  test "the staff invitation carries a link that finds the invitation" do
    member = create(:agency_membership, :invited, agency: @agency, invited_by: @admin)

    email = AgencyMailer.staff_invitation(member)

    assert_equal [ member.user.email ], email.to
    assert_equal "Join Northwind Partners on Aixle Flow", email.subject
    assert_equal member, AgencyMembership.find_by_token_for(:invitation, link_token(email, "agency_invitations"))
  end

  test "a proposal goes to its address with a link that finds it" do
    proposal = create(:agency_client_request, :proposal, agency: @agency, email: "owner@fabrikam.example",
                                                         workspace_name: "Fabrikam", requested_by: @admin)

    email = AgencyMailer.proposal(proposal)

    assert_equal [ "owner@fabrikam.example" ], email.to
    assert_equal proposal, AgencyClientRequest.find_by_token_for(:proposal, link_token(email, "agency_proposals"))
  end

  test "the answer to a request reaches whoever sent it" do
    company = create(:company, name: "Contoso")
    request = create(:agency_client_request, agency: @agency, company: company, requested_by: @admin,
                                             state: "completed")

    email = AgencyMailer.request_answered(request)

    assert_equal [ @admin.email ], email.to
    assert_equal "Your request to Contoso was accepted", email.subject
  end

  test "no mail about clients given when none of them exists any more" do
    assert_no_emails { AgencyMailer.clients_given(@agency.id, @admin.id, [ 0 ]).deliver_now }
  end
end
