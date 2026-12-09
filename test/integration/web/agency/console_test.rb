# frozen_string_literal: true

require "test_helper"

class Web::Agency::ConsoleTest < ActionDispatch::IntegrationTest
  include ActionMailer::TestHelper

  setup do
    enable_agencies!
    @agency = create(:agency, name: "Northwind Partners")
    @client = create(:company, :trialing, name: "Contoso")
    AgencyAttachment.start!(agency: @agency, company: @client, source: "operator")
    @admin = create(:agency_membership, :admin, :all_clients, agency: @agency, user: person).user
    @member = create(:agency_membership, agency: @agency, user: person).user
  end

  def slug = @agency.slug
  def person(**attributes) = create(:user, password: AuthHelper::TEST_PASSWORD, **attributes)

  test "the agency's people reach every page of the console" do
    sign_in_as(@member)

    {
      agency_dashboard_path(agency_slug: slug) => "Agency/Dashboard",
      agency_clients_path(agency_slug: slug) => "Agency/Clients/Index",
      agency_client_path(agency_slug: slug, id: @client.id) => "Agency/Clients/Show",
      agency_staff_index_path(agency_slug: slug) => "Agency/Staff/Index",
      agency_templates_path(agency_slug: slug) => "Agency/Templates/Index",
      agency_attention_path(agency_slug: slug) => "Attention/Index"
    }.each do |path, component|
      get path
      assert_inertia_page component
    end
    assert_equal "member", inertia.props[:agency][:role]
  end

  test "the console's Needs attention covers the agency's clients and none of the person's own workspaces" do
    own = create(:company, name: "Own shop")
    create(:company_membership, user: @admin, company: own, role: "admin")
    Agencies::AccessSync.for_agency(@agency)
    [ @client, own ].each do |company|
      project = create(:project, company: company, owner: @admin)
      create(:workflow_run, :failed, project: project, workflow: create(:workflow, scope: project), user: @admin)
    end
    sign_in_as(@admin)

    get agency_attention_path(agency_slug: slug)

    assert_inertia_page "Attention/Index"
    assert_equal [ "Contoso" ], inertia.props[:items].map { |item| item[:companyName] }.uniq
  end

  test "the person's agent logins open on the profile inside one of their clients, or not without a client" do
    sign_in_as(@admin)
    get connect_agency_agents_path(agency_slug: slug)
    assert_redirected_to profile_path
    assert_equal @client.id, session[:current_company_id]

    sign_in_as(@member)
    get connect_agency_agents_path(agency_slug: slug)
    assert_redirected_to agency_console_path(agency_slug: slug)
  end

  test "anyone else, or anyone while agencies are off, finds nothing there" do
    sign_in_as(person(company: @client, membership_role: "admin"))
    get agency_clients_path(agency_slug: slug)
    assert_response :not_found

    FeatureFlag.find_by!(key: "agencies").update!(enabled: false)
    Current.feature_snapshot = nil
    sign_in_as(@admin)
    get agency_clients_path(agency_slug: slug)
    assert_response :not_found
  end

  test "an admin invites a person and gives them one client; a member cannot" do
    sign_in_as(@member)
    post agency_staff_index_path(agency_slug: slug), params: { email: "new@example.com" }
    assert_nil User.find_by(email: "new@example.com")

    sign_in_as(@admin)
    post agency_staff_index_path(agency_slug: slug),
         params: { email: "New@Example.com", role: "member", client_role: "viewer", company_ids: [ @client.id ] }

    assert_redirected_to agency_staff_index_path(agency_slug: slug)
    invited = @agency.agency_memberships.joins(:user).find_by!(users: { email: "new@example.com" })
    assert invited.invited?
    assert_equal [ @client.id ], invited.client_assignments.pluck(:company_id)
    assert_enqueued_email_with AgencyMailer, :staff_invitation, args: [ invited ]
  end

  test "an admin cannot remove themselves from the staff" do
    sign_in_as(@admin)
    own = @agency.agency_memberships.find_by!(user: @admin)

    delete agency_staff_path(agency_slug: slug, id: own.id)

    assert own.reload.active?
  end

  test "the person accepts from the link and lands in the console with access to their client" do
    sign_in_as(@admin)
    post agency_staff_index_path(agency_slug: slug), params: { email: "ann@example.com", company_ids: [ @client.id ] }
    invited = @agency.agency_memberships.joins(:user).find_by!(users: { email: "ann@example.com" })
    delete logout_path

    token = invited.generate_token_for(:invitation)
    get agency_invitation_path(token: token)
    assert_inertia_page "Agency/Invitation"
    assert_equal "accept", inertia.props[:state]

    post agency_invitation_path(token: token)

    assert_redirected_to agency_console_path(agency_slug: slug)
    assert invited.reload.active?
    assert CompanyMembership.find_by!(user: invited.user, company: @client).active?
  end

  test "an admin proposes a workspace, and its first admin creates it attached to the agency" do
    sign_in_as(@admin)
    post agency_client_requests_path(agency_slug: slug),
         params: { kind: "proposal", email: "owner@fabrikam.example", workspace_name: "Fabrikam" }
    proposal = @agency.client_requests.sole
    assert_enqueued_email_with AgencyMailer, :proposal, args: [ proposal ]
    delete logout_path

    token = proposal.generate_token_for(:proposal)
    get agency_proposal_path(token: token)
    assert_inertia_page "Agency/Proposal"
    assert_equal "Fabrikam", inertia.props[:workspaceName]

    post agency_proposal_path(token: token), params: { accept_terms: "1" }

    company = Company.find_by!(name: "Fabrikam")
    assert @agency.client?(company)
    assert CompanyMembership.find_by!(user: @admin, company: company).active?
    assert_equal "completed", proposal.reload.state
  end

  test "an unanswered request is one row per address, naming no workspace, and withdraws as one" do
    first = create(:company, name: "Fabrikam")
    second = create(:company, name: "Tailspin")
    admin = person(company: first, membership_role: "admin")
    create(:company_membership, company: second, user: admin, role: "admin")
    sign_in_as(@admin)

    post agency_client_requests_path(agency_slug: slug), params: { kind: "request", email: admin.email }
    post agency_client_requests_path(agency_slug: slug), params: { kind: "request", email: "nobody@example.com" }
    get agency_clients_path(agency_slug: slug)

    rows = inertia.props[:requests]
    assert_equal [ "nobody@example.com", admin.email ], rows.pluck(:email)
    assert_equal [ nil, nil ], rows.pluck(:companyName)

    delete agency_client_request_path(agency_slug: slug, id: rows.last[:id])
    assert_equal %w[withdrawn withdrawn], @agency.client_requests.where(email: admin.email).pluck(:state)
  end

  test "releasing a client ends the attachment and the agency's access there" do
    sign_in_as(@admin)

    post release_agency_client_path(agency_slug: slug, id: @client.id)

    assert_redirected_to agency_clients_path(agency_slug: slug)
    assert_not @agency.client?(@client)
    assert CompanyMembership.find_by!(user: @admin, company: @client).revoked?
  end

  test "a person on the staff with no workspace yet signs in to the console rather than being refused" do
    sign_in_as(@member)

    assert_redirected_to agency_console_path(agency_slug: slug)
    get login_path
    assert_redirected_to agency_console_path(agency_slug: slug)
  end
end
