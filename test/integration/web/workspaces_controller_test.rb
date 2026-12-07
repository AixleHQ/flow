# frozen_string_literal: true

require "test_helper"

class Web::WorkspacesControllerTest < ActionDispatch::IntegrationTest
  include ActionMailer::TestHelper

  setup { with_mode(Deployment::SAAS) }

  # Registration is off by default, so a suite about signing up says so rather
  # than inheriting whatever the environment left in the settings file.
  def with_mode(mode, registration: true)
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: mode))
    Settings.stubs(:registration).returns(Hashie::Mash.new(enabled: registration))
  end

  def valid_params(**over)
    { workspace: { name: "Acme Robotics", email: "dana@acme-robotics.example" }.merge(over) }
  end

  def ticket(**over)
    WorkspaceSignupTicket.issue(
      **{ name: "Acme Robotics", email: "dana@acme-robotics.example" }.merge(over)
    )
  end

  def acme = Company.find_by(email_domain: "acme-robotics.example")

  # -- A stranger ------------------------------------------------------------

  test "a stranger can open the form and is asked for an address" do
    get new_workspace_path

    assert_inertia_page "Workspaces/NewPage"
    assert_inertia_props { |props| assert props[:needsEmail] }
  end

  test "the form says how long the workspace is free" do
    Settings.stubs(:trial).returns(Hashie::Mash.new(days: 14))

    get new_workspace_path

    assert_inertia_props { |props| assert_equal 14, props[:trialDays] }
  end

  # Nothing is written on their say-so: the address is unproved until the link
  # sent to it comes back.
  test "a stranger's answers are emailed, not written" do
    assert_no_difference [ "Company.count", "User.count" ] do
      assert_enqueued_emails 1 do
        post workspace_path, params: valid_params
      end
    end

    assert_redirected_to new_workspace_path(sent: "dana@acme-robotics.example")
  end

  test "the screen says which inbox to open" do
    get new_workspace_path(sent: "dana@acme-robotics.example")

    assert_inertia_props { |props| assert_equal "dana@acme-robotics.example", props[:sentTo] }
  end

  test "answers that do not validate are not emailed" do
    assert_enqueued_emails 0 do
      post workspace_path, params: valid_params(name: " ")
    end
  end

  test "an address that is not one is refused before any mail goes out" do
    assert_enqueued_emails 0 do
      post workspace_path, params: valid_params(email: "dana at acme")
    end
  end

  # Refused before the mail goes out, so a squatter cannot even make us send to
  # an address at a service they do not own.
  test "a public mail service never reaches the inbox" do
    assert_enqueued_emails 0 do
      post workspace_path, params: valid_params(email: "dana@gmail.com")
    end

    assert_nil Company.find_by(email_domain: "gmail.com")
  end

  test "a domain that already has a workspace never reaches the inbox" do
    create(:company, email_domain: "acme-robotics.example")

    assert_enqueued_emails 0 do
      post workspace_path, params: valid_params
    end
  end

  # The page reads these keys, and the Inertia prop_transformer camelises every
  # prop on the way out — errors included. A refusal the server spells
  # email_domain arrives as emailDomain, and reading the other spelling swallows
  # it: the form comes back untouched with nothing to explain why.
  test "a refusal reaches the form under the key the page reads" do
    create(:company, email_domain: "acme-robotics.example")

    post workspace_path, params: valid_params
    follow_redirect!

    assert_inertia_props do |props|
      assert_match(/already has a workspace/, Array(props.dig(:errors, :emailDomain)).join)
    end
  end

  # -- The link --------------------------------------------------------------

  test "opening the link creates the workspace and signs its owner in" do
    get confirm_workspace_path(token: ticket)

    assert_redirected_to onboarding_path
    owner = User.find_by(email: "dana@acme-robotics.example")
    assert_equal "admin", owner.company_memberships.find_by(company: acme).role
    assert_equal 1, SessionConcurrencyLimit.for_company(acme.id)

    follow_redirect!
    assert_response :success
  end

  test "an existing account owns it rather than a second one" do
    existing = create(:user, email: "dana@acme-robotics.example")

    assert_no_difference "User.count" do
      get confirm_workspace_path(token: ticket)
    end

    assert_equal existing, acme.company_memberships.first.user
  end

  test "a tampered link creates nothing" do
    token = ticket

    assert_no_difference [ "Company.count", "User.count" ] do
      get confirm_workspace_path(token: "#{token}x")
    end

    assert_redirected_to new_workspace_path
  end

  test "an expired link creates nothing" do
    token = ticket
    travel WorkspaceSignupTicket::TTL + 1.minute

    assert_no_difference "Company.count" do
      get confirm_workspace_path(token: token)
    end
  end

  # The link is not single-use -- nothing is stored to mark it spent -- so the
  # unique domain is what stops a second click making a second workspace.
  test "opening the same link twice makes one workspace" do
    token = ticket
    get confirm_workspace_path(token: token)

    assert_no_difference "Company.count" do
      get confirm_workspace_path(token: token)
    end
  end

  # Someone invited into a client's workspace still owns their own domain.
  test "a link for someone already in another workspace makes theirs and opens it" do
    user = create(:user, email: "dana@acme-robotics.example")
    create(:company_membership, :viewer, user: user, company: create(:company), state: "active")

    get confirm_workspace_path(token: ticket)

    assert_equal "admin", user.company_memberships.find_by!(company: acme).role
    follow_redirect!
    assert_equal acme.id, user.reload.last_company_id
  end

  test "a link for an account that cannot sign in creates nothing" do
    create(:user, email: "dana@acme-robotics.example", state: "suspended")

    assert_no_difference "Company.count" do
      get confirm_workspace_path(token: ticket)
    end
  end

  # -- Terms -------------------------------------------------------------------

  def require_terms = Settings.stubs(:legal).returns(Hashie::Mash.new(acceptance_required: true))

  test "the form links the terms its creator has to accept" do
    require_terms

    get new_workspace_path

    assert_inertia_props do |props|
      assert_equal legal_terms_of_service_path, props.dig(:terms, :termsOfServiceUrl)
      assert_equal legal_terms_of_use_path, props.dig(:terms, :termsOfUseUrl)
    end
  end

  test "no workspace is created for somebody who did not accept the terms" do
    require_terms
    sign_in_as(create(:user, email: "dana@acme-robotics.example", password: AuthHelper::TEST_PASSWORD))

    assert_no_difference [ "Company.count", "LegalAcceptance.count" ] do
      post workspace_path, params: { workspace: { name: "Acme Robotics" } }
    end

    follow_redirect!
    assert_inertia_props { |props| assert_match(/must be accepted/, Array(props.dig(:errors, :acceptTerms)).join) }
  end

  test "its creator accepts the Terms of Service for the company and the Terms of Use for themselves" do
    require_terms
    user = create(:user, email: "dana@acme-robotics.example", password: AuthHelper::TEST_PASSWORD)
    sign_in_as(user)

    post workspace_path, params: { workspace: { name: "Acme Robotics", accept_terms: "1" } }

    assert_redirected_to onboarding_path
    assert LegalAcceptance.current?(LegalDocument::TERMS_OF_SERVICE, company: acme)
    assert LegalAcceptance.current?(LegalDocument::TERMS_OF_USE, user: user)
  end

  def emailed_token
    mail = ActionMailer::Base.deliveries.last
    href = (mail.html_part || mail).body.decoded[%r{href="([^"]*/workspace/confirm\?[^"]+)"}, 1]
    Rack::Utils.parse_query(URI.parse(CGI.unescapeHTML(href)).query)["token"]
  end

  # The evidence is of the person ticking the box, not of whatever opens the
  # link: a mail scanner, another device, the next morning.
  test "a stranger's acceptance is recorded as they gave it, when the link is opened" do
    require_terms
    ticked_at = Time.zone.local(2026, 11, 2, 9, 30)

    travel_to(ticked_at) do
      perform_enqueued_jobs do
        post workspace_path, params: valid_params(accept_terms: "1"),
                             env: { "REMOTE_ADDR" => "198.51.100.4" }, headers: { "User-Agent" => "FormBrowser/1.0" }
      end
    end
    travel_to(ticked_at + 3.hours) do
      get confirm_workspace_path(token: emailed_token), env: { "REMOTE_ADDR" => "203.0.113.9" },
                                                        headers: { "User-Agent" => "MailApp/2.0" }
    end

    owner = User.find_by!(email: "dana@acme-robotics.example")
    assert LegalAcceptance.current?(LegalDocument::TERMS_OF_SERVICE, company: acme)
    assert LegalAcceptance.current?(LegalDocument::TERMS_OF_USE, user: owner)
    assert_equal [ [ ticked_at, "198.51.100.4", "FormBrowser/1.0" ] ] * 2,
                 LegalAcceptance.order(:id).map { |row| [ row.accepted_at, row.ip_address, row.user_agent ] }
  end

  test "a link issued before the terms changed creates nothing" do
    require_terms
    LegalDocument.stubs(:fingerprint).returns("terms_of_service@2020-01-01 terms_of_use@2020-01-01")
    stale = ticket(acceptance: LegalAcceptance::Evidence.new(accepted_at: Time.current, ip_address: nil, user_agent: nil))
    LegalDocument.unstub(:fingerprint)

    assert_no_difference "Company.count" do
      get confirm_workspace_path(token: stale)
    end
  end

  # -- Someone already signed in ---------------------------------------------

  test "a signed-in person's workspace is created without an email round trip" do
    sign_in_as(create(:user, email: "dana@acme-robotics.example", password: AuthHelper::TEST_PASSWORD))

    assert_enqueued_emails 0 do
      post workspace_path, params: { workspace: { name: "Acme Robotics" } }
    end

    assert_redirected_to onboarding_path
    assert_equal 1, SessionConcurrencyLimit.for_company(acme.id)
  end

  # Their address is the one they proved, whatever the form body claims.
  test "a signed-in person cannot claim a domain that is not theirs" do
    sign_in_as(create(:user, email: "dana@acme-robotics.example", password: AuthHelper::TEST_PASSWORD))

    post workspace_path, params: valid_params(email: "someone@northwind.example")

    assert_nil Company.find_by(email_domain: "northwind.example")
  end

  # The form could only refuse their domain, and the refusal was about a field a
  # signed-in person is never shown — so the page names the workspace instead.
  test "someone whose domain already has a workspace is shown the way into it" do
    create(:company, :auto_accept, name: "Acme Robotics", email_domain: "acme-robotics.example")
    sign_in_as(create(:user, email: "dana@acme-robotics.example", password: AuthHelper::TEST_PASSWORD))

    get new_workspace_path

    assert_inertia_props do |props|
      assert_equal "Acme Robotics", props.dig(:claimedDomain, :workspaceName)
      assert_includes props.dig(:claimedDomain, :joinMethods), "Google"
    end
  end

  test "a free domain gets the form" do
    sign_in_as(create(:user, email: "dana@acme-robotics.example", password: AuthHelper::TEST_PASSWORD))

    get new_workspace_path

    assert_inertia_props { |props| assert_nil props[:claimedDomain] }
  end

  def member_elsewhere
    user = create(:user, email: "dana@acme-robotics.example", password: AuthHelper::TEST_PASSWORD)
    create(:company_membership, :viewer, user: user, company: create(:company, name: "Client Co"), state: "active")
    sign_in_as(user)
    user
  end

  test "someone already in another workspace gets the form for their own domain" do
    member_elsewhere

    get new_workspace_path

    assert_response :success
    assert_inertia_props do |props|
      assert_nil props[:claimedDomain]
      assert_equal true, props[:hasWorkspace] # rubocop:disable Minitest/AssertTruthy
    end
  end

  test "someone already in another workspace creates theirs and lands in it" do
    user = member_elsewhere

    post workspace_path, params: { workspace: { name: "Acme Robotics" } }

    assert_equal "admin", user.company_memberships.find_by!(company: acme).role
    follow_redirect!
    assert_equal acme.id, user.reload.last_company_id
  end

  # The Terms bind whoever ticks the box, and an operator is not that person.
  test "an operator impersonating someone cannot create a workspace in their name" do
    victim = create(:user, :onboarding_completed, company: create(:company), email: "dana@acme-robotics.example")
    sign_in_as(create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD))
    post impersonate_admin_user_path(victim)

    assert_no_difference "Company.count" do
      post workspace_path, params: { workspace: { name: "Acme Robotics" } }
    end
  end

  # Signing in again joins a member to nothing (auto-join takes only people with
  # no workspace), so no sign-in is offered.
  test "a member whose domain has a workspace they are not in is pointed to an invitation" do
    create(:company, :auto_accept, name: "Acme Robotics", email_domain: "acme-robotics.example")
    member_elsewhere

    get new_workspace_path

    assert_inertia_props do |props|
      assert_equal "Acme Robotics", props.dig(:claimedDomain, :workspaceName)
      assert_empty props.dig(:claimedDomain, :joinMethods)
      assert_equal false, props.dig(:claimedDomain, :member) # rubocop:disable Minitest/RefuteFalse
    end
  end

  test "a member whose domain is their own workspace is told they are already in it" do
    own = create(:company, :domain_unverified, name: "Acme Robotics", email_domain: "acme-robotics.example")
    user = create(:user, :employee, company: own, email: "dana@acme-robotics.example", password: AuthHelper::TEST_PASSWORD)
    sign_in_as(user)

    get new_workspace_path

    assert_inertia_props do |props|
      assert_equal "Acme Robotics", props.dig(:claimedDomain, :workspaceName)
      assert_equal true, props.dig(:claimedDomain, :member) # rubocop:disable Minitest/AssertTruthy
    end
  end

  # Every other screen would render empty for someone with no company, so there
  # is one place for them to be until they have one.
  test "someone with no company is sent here from anywhere else" do
    sign_in_as(create(:user, password: AuthHelper::TEST_PASSWORD))

    get "/company/projects"

    assert_redirected_to new_workspace_path
  end

  # -- A buyer arriving from AWS Marketplace ---------------------------------
  #
  # They have paid, and they are signed out: the fulfilment URL signs out
  # whoever was on the browser, because in AWS the subscribe button is usually
  # pressed by somebody who will never open the product. So this is the one
  # person who reaches the form with money down and no session.

  # Driven through the real fulfilment URL rather than by writing the session,
  # because being signed out is half of what this has to cope with and the
  # controller is what does the signing out.
  def arrive_from_marketplace
    Billing::MarketplaceSellerClient.stubs(:new).returns(FakeMarketplaceSellerClient.new)
    post marketplace_registration_landing_path, params: { "x-amzn-marketplace-token" => "tok" }
    follow_redirect!
    follow_redirect!
  end

  # Without this they are refused on a field with "already has a workspace — ask
  # someone there to invite you", which is advice for a stranger and the wrong
  # thing to tell somebody who has just paid.
  test "a buyer whose domain already has a workspace is shown that, not a field error" do
    create(:company, email_domain: "acme-robotics.example")
    arrive_from_marketplace

    post workspace_path, params: valid_params
    follow_redirect!

    assert_inertia_props do |props|
      assert_equal "acme-robotics.example", props.dig(:claimedDomain, :domain)
      assert props[:marketplaceSubscription], "the screen has to say what became of the subscription"
      assert_equal "dana@acme-robotics.example", props[:suggestedEmail],
                   "the address has to survive the refusal, or the next render cannot work the domain out"
    end
  end

  # Telling a visitor whether a domain has a workspace, and what it is called, is
  # not ours to give away on an address they merely typed. A paid subscription is
  # what makes a buyer not an arbitrary visitor.
  test "a stranger typing the same address is told nothing about the domain" do
    create(:company, email_domain: "acme-robotics.example")

    post workspace_path, params: valid_params
    follow_redirect!

    assert_inertia_props do |props|
      assert_nil props[:claimedDomain]
      assert_not props[:marketplaceSubscription]
    end
  end

  test "a buyer at a free domain still gets the form" do
    arrive_from_marketplace

    assert_inertia_props do |props|
      assert_nil props[:claimedDomain]
      assert props[:marketplaceSubscription]
    end
  end

  # -- Where this is not the product -----------------------------------------

  # The screens ship before the product is ready to take strangers, so they are
  # behind a flag an operator turns on — and a half-open door is worse than a
  # closed one, so it closes the form itself, not just the link to it.
  test "the form is closed while registration is off" do
    with_mode(Deployment::SAAS, registration: false)

    get new_workspace_path

    assert_redirected_to login_path(error: "no_workspace")
  end

  test "no mail goes out while registration is off" do
    with_mode(Deployment::SAAS, registration: false)

    assert_enqueued_emails 0 do
      post workspace_path, params: valid_params
    end
  end

  test "a link issued before it was switched off creates nothing" do
    token = ticket
    with_mode(Deployment::SAAS, registration: false)

    assert_no_difference "Company.count" do
      get confirm_workspace_path(token: token)
    end
  end


  test "self-hosted refuses the whole path" do
    with_mode(Deployment::SELF_HOSTED)

    get new_workspace_path

    assert_redirected_to login_path(error: "no_workspace")
  end

  test "marketplace refuses the link too" do
    with_mode(Deployment::AWS_MARKETPLACE)

    assert_no_difference "Company.count" do
      get confirm_workspace_path(token: ticket)
    end
  end

  # The trial runs one worker; the number is the company's to choose once it pays.
  test "a worker count sent with the form is ignored" do
    sign_in_as(create(:user, email: "dana@acme-robotics.example", password: AuthHelper::TEST_PASSWORD))

    post workspace_path, params: { workspace: { name: "Acme Robotics", max_sessions: "9" } }

    assert_equal 1, SessionConcurrencyLimit.for_company(acme.id)
  end
end
