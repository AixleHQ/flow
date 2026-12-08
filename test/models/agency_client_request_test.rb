# frozen_string_literal: true

require "test_helper"

class AgencyClientRequestTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include ActionMailer::TestHelper

  setup do
    @agency = create(:agency)
    @consultant = create(:agency_membership, :all_clients, agency: @agency).user
    @client_admin = create(:user)
  end

  test "a workspace on its trial is attached as soon as its admin accepts" do
    company = create(:company, :trialing)
    request = create(:agency_client_request, agency: @agency, company: company)

    attachment = request.accept!(by: @client_admin)

    assert_equal "completed", request.reload.state
    assert_equal company, attachment.company
    assert_equal "requested_by_agency", attachment.source
    assert CompanyMembership.find_by(user: @consultant, company: company).active?
    assert_enqueued_email_with AgencyMailer, :request_answered, args: [ request ]
  end

  test "a workspace already paying us waits for an operator, who attaches it" do
    company = create(:company, :subscribed)
    operator = create(:user, :super_admin)
    request = create(:agency_client_request, agency: @agency, company: company)

    assert_nil request.accept!(by: @client_admin)
    assert_equal "awaiting_approval", request.reload.state
    assert_not @agency.client?(company)

    request.approve!(by: operator)

    assert_equal "completed", request.reload.state
    assert_equal operator, @agency.attachments.live.find_by!(company: company).approved_by
  end

  test "a rejected request leaves the workspace as it was" do
    company = create(:company, :managed_by_aixle)
    request = create(:agency_client_request, agency: @agency, company: company)
    request.accept!(by: @client_admin)

    request.reject!(by: create(:user, :super_admin))

    assert_equal "rejected", request.reload.state
    assert_not @agency.client?(company)
    assert_nil CompanyMembership.find_by(user: @consultant, company: company)
  end

  test "a request cannot be answered once it has expired, declined or been withdrawn" do
    company = create(:company, :trialing)
    stale = create(:agency_client_request, agency: @agency, company: company, expires_at: 1.minute.ago)
    assert_raises(ActiveRecord::RecordInvalid) { stale.accept!(by: @client_admin) }

    declined = create(:agency_client_request, agency: @agency, company: company)
    declined.decline!(by: @client_admin)
    assert_raises(ActiveRecord::RecordInvalid) { declined.accept!(by: @client_admin) }

    withdrawn = create(:agency_client_request, agency: @agency, company: company)
    withdrawn.withdraw!
    assert_raises(ActiveRecord::RecordInvalid) { withdrawn.accept!(by: @client_admin) }
    assert_not @agency.client?(company)
  end

  test "a proposal is fulfilled by the workspace its recipient creates" do
    proposal = create(:agency_client_request, :proposal, agency: @agency)
    company = create(:company, :trialing)
    owner = create(:user, company: company, membership_role: "admin")

    attachment = proposal.fulfil_proposal!(company, owner: owner)

    assert_equal "completed", proposal.reload.state
    assert_equal company, proposal.company
    assert_equal "proposed_by_agency", attachment.source
    assert CompanyMembership.find_by(user: @consultant, company: company).active?
  end

  test "a proposal must name its workspace, and the address is kept lower case" do
    proposal = build(:agency_client_request, :proposal, agency: @agency, workspace_name: nil, email: " Ann@Example.COM ")

    assert_not proposal.valid?
    assert_includes proposal.errors[:workspace_name], "can't be blank"
    assert_equal "ann@example.com", proposal.email
  end

  test "a workspace we carry or one already paying waits for an operator, one on its trial does not" do
    assert Agencies::Approval.needed?(create(:company, :managed_by_aixle, billing_state: "trialing"))
    assert Agencies::Approval.needed?(create(:company, :subscribed))
    assert_not Agencies::Approval.needed?(create(:company, :trialing))
  end
end
