# frozen_string_literal: true

require "test_helper"

class Attention::FeedTest < ActiveSupport::TestCase
  setup do
    @user = create(:user)
    @alpha = create(:company, name: "Alpha")
    @beta = create(:company, name: "Beta")
    create(:company_membership, user: @user, company: @alpha)
    create(:company_membership, user: @user, company: @beta, role: "owner")
  end

  def failed_run_in(company, owner: @user)
    project = create(:project, company: company, owner: owner)
    create(:workflow_run, :failed, project: project, workflow: create(:workflow, scope: project), user: owner)
  end

  test "failed runs in every workspace the person is in, and only in projects they can open" do
    failed_run_in(@alpha)
    failed_run_in(@beta)
    failed_run_in(@alpha, owner: create(:user, company: @alpha))
    elsewhere = create(:company)
    failed_run_in(elsewhere, owner: create(:user, company: elsewhere))

    items = Attention::Feed.new(@user).items.select { |item| item.kind == "failed_run" }

    assert_equal %w[Alpha Beta], items.map { |item| item.company.name }.sort
  end

  test "a workspace stopped for billing reaches its owners only" do
    gamma = create(:company, name: "Gamma")
    create(:company_membership, user: @user, company: gamma, role: "admin")
    [ @alpha, @beta, gamma ].each do |company|
      company.update!(billing_state: "blocked", billing_block_reason: "payment_failed")
    end

    items = Attention::Feed.new(@user).items.select { |item| item.kind == "billing_blocked" }

    assert_equal [ "Beta" ], items.map { |item| item.company.name }
  end

  test "a client's billing never reaches the agency's people, even its admins there" do
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @beta)
    consultant = create(:agency_membership, :admin, :all_clients, agency: agency, client_role: "admin").user
    Agencies::AccessSync.for_agency(agency)
    @beta.update!(billing_state: "blocked", billing_block_reason: "payment_failed")

    assert CompanyMembership.find_by!(user: consultant, company: @beta).admin?
    assert_empty(Attention::Feed.new(consultant).items.select { |item| item.kind == "billing_blocked" })
  end

  test "an agency's login in error shows once, however many clients use it" do
    agency = create(:agency)
    [ @alpha, @beta ].each { |company| create(:agency_attachment, agency: agency, company: company) }
    consultant = create(:agency_membership, :all_clients, agency: agency).user
    create(:agent_credential, user: consultant, agency: agency, status: "error", refresh_error: "invalid_grant")

    items = Attention::Feed.new(consultant).items.select { |item| item.kind == "agent_login" }

    assert_equal [ "/agency/#{agency.slug}/agents/connect" ], items.map(&:path)
  end
end
