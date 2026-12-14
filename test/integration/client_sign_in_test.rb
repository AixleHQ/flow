# frozen_string_literal: true

require "test_helper"

# Aixle's own apps (Aixle Work, the CLI) signing a person in through the same
# OAuth server as MCP clients, with the `cli` scope only they may ask for
# (docs/design/client-api.md).
class ClientSignInTest < ActionDispatch::IntegrationTest
  MAC_CHROME = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) " \
               "Chrome/131.0.0.0 Safari/537.36"
  REDIRECT_URI = "http://127.0.0.1:53682/callback"
  CURSOR_REDIRECT_URI = "cursor://anysphere.cursor-retrieval/oauth/callback"

  setup do
    @company = create(:company, name: "Acme")
    @user = create(:user, :onboarding_completed, company: @company,
                          password: AuthHelper::TEST_PASSWORD, password_confirmation: AuthHelper::TEST_PASSWORD)
    @verifier = SecureRandom.urlsafe_base64(48)
    @challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(@verifier), padding: false)
    @work = MCPAuth::FirstPartyClients.client_id("work")
  end

  def authorize_params(client_id = @work, redirect_uri: REDIRECT_URI, **overrides)
    { response_type: "code", client_id: client_id, redirect_uri: redirect_uri, code_challenge: @challenge,
      code_challenge_method: "S256", state: "st-1", scope: "mcp cli" }.merge(overrides)
  end

  def redirect_params = Rack::Utils.parse_query(URI.parse(response.location).query)

  def sign_in_app(client_id = @work, redirect_uri: REDIRECT_URI, headers: {}, **overrides)
    sign_in_as(@user)
    post mcp_oauth_authorize_path, params: authorize_params(client_id, redirect_uri:, decision: "allow", **overrides),
                                   headers: headers
    post "/mcp-oauth/token", params: { grant_type: "authorization_code", code: redirect_params.fetch("code"),
                                       redirect_uri: redirect_uri, client_id: client_id, code_verifier: @verifier }
    assert_response :ok
    response.parsed_body
  end

  def register_cursor
    post "/mcp-oauth/register", params: { client_name: "Cursor", redirect_uris: [ CURSOR_REDIRECT_URI ] }.to_json,
                                headers: { "Content-Type" => "application/json" }
    response.parsed_body["client_id"]
  end

  def mcp(token)
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }.to_json,
                 headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                            "Authorization" => "Bearer #{token}" }
  end

  def me(token)
    get api_client_v1_me_path, headers: { "Authorization" => "Bearer #{token}" }
  end

  test "Aixle Work is known without fetching its document, and the consent screen says so" do
    get mcp_oauth_client_document_path("work")
    assert_equal @work, response.parsed_body["client_id"]
    assert_includes response.parsed_body["redirect_uris"], "http://127.0.0.1/callback"
    get mcp_oauth_client_document_path("someone-else")
    assert_response :not_found

    sign_in_as(@user)
    get mcp_oauth_authorize_path(authorize_params)

    assert_inertia_page "Integrations/McpAuthorize"
    assert_inertia_props do |props|
      assert_equal "ready", props[:state]
      assert_equal "Aixle Work", props[:client][:label]
      assert props[:client][:verified]
      assert props[:client][:firstParty]
      assert_equal %w[mcp cli], props[:scopes]
    end
  end

  test "Aixle Work signs in with both scopes, and both the client API and the MCP server answer it" do
    tokens = sign_in_app

    assert_equal "mcp cli", tokens["scope"]
    me(tokens["access_token"])
    assert_response :ok
    mcp(tokens["access_token"])
    assert_response :ok
  end

  test "each sign-in of Aixle Work puts an item in the Inbox, with the browser and address" do
    tokens = sign_in_app(headers: { "User-Agent" => MAC_CHROME, "REMOTE_ADDR" => "203.0.113.7" })

    get api_client_v1_notifications_path, headers: { "Authorization" => "Bearer #{tokens['access_token']}" }

    item = response.parsed_body["data"].sole
    assert_equal [ "app.signed_in", "Aixle Work signed in to your account", nil ],
                 item.values_at("kind", "text", "company")
    assert_equal [ "Chrome on macOS", "203.0.113.7" ], item["details"]
    assert_match %r{/profile/security\z}, item["url"]
  end

  test "the app cannot mark that item read or archive it" do
    tokens = sign_in_app
    notice = Notification.sole

    patch api_client_v1_notification_path(notice), params: { read: true, archived: true }, as: :json,
                                                   headers: { "Authorization" => "Bearer #{tokens['access_token']}" }

    assert_response :forbidden
    assert notice.reload.unread?
  end

  test "an MCP client's sign-in puts nothing in the Inbox" do
    cursor = register_cursor
    sign_in_as(@user)

    post mcp_oauth_authorize_path,
         params: authorize_params(cursor, redirect_uri: CURSOR_REDIRECT_URI, scope: "mcp", decision: "allow")

    assert_equal 1, MCPAuthGrant.count
    assert_equal 0, Notification.count
  end

  test "an app may not register under the name of one of Aixle's own" do
    [ "Aixle Work", "aixle-cli", "Аixle Work", "A I X L E", "AlxIe" ].each do |name|
      post "/mcp-oauth/register", params: { client_name: name, redirect_uris: [ REDIRECT_URI ] }.to_json,
                                  headers: { "Content-Type" => "application/json" }

      assert_response :bad_request, name
      assert_equal "invalid_client_metadata", response.parsed_body["error"]
    end

    post "/mcp-oauth/register", params: { client_name: "Claude Code (aixle)", redirect_uris: [ REDIRECT_URI ] }.to_json,
                                headers: { "Content-Type" => "application/json" }
    assert_response :created
  end

  test "an app registered under such a name before cannot be allowed" do
    posing = MCPAuthClient.register!(client_name: "Aixle Work", redirect_uris: [ REDIRECT_URI ])
    sign_in_as(@user)

    get mcp_oauth_authorize_path(authorize_params(posing.client_id, scope: "mcp"))

    assert_inertia_page "Integrations/McpAuthorize"
    assert_inertia_props do |props|
      assert_equal "invalid", props[:state]
      assert_equal "This app calls itself by the name of one of Aixle's own apps", props[:message]
    end
  end

  test "an app that asks only to sign in is not let into the MCP server" do
    tokens = sign_in_app(scope: "cli")

    mcp(tokens["access_token"])

    assert_response :forbidden
    assert_match(/error="insufficient_scope", scope="mcp"/, response.headers["WWW-Authenticate"])
  end

  test "another app that asks for every scope connects to the MCP server, without the cli scope" do
    cursor = register_cursor

    tokens = sign_in_app(cursor, redirect_uri: CURSOR_REDIRECT_URI, scope: "mcp cli")

    assert_equal "mcp", tokens["scope"]
    mcp(tokens["access_token"])
    assert_response :ok
    me(tokens["access_token"])
    assert_response :forbidden
  end

  test "a scope Aixle does not know is left out, so an app that asks for none of its own gets the MCP server" do
    tokens = sign_in_app(register_cursor, redirect_uri: CURSOR_REDIRECT_URI, scope: "openid offline_access")

    assert_equal "mcp", tokens["scope"]
  end

  test "disabling MCP access takes the MCP server from Aixle Work and keeps it signed in" do
    cursor_tokens = sign_in_app(register_cursor, redirect_uri: CURSOR_REDIRECT_URI, scope: "mcp")
    work_tokens = sign_in_app

    delete disable_mcp_token_profile_path

    mcp(cursor_tokens["access_token"])
    assert_response :unauthorized
    mcp(work_tokens["access_token"])
    assert_response :forbidden
    me(work_tokens["access_token"])
    assert_response :ok
    post "/mcp-oauth/token", params: { grant_type: "refresh_token", refresh_token: work_tokens["refresh_token"] }
    assert_equal "cli", response.parsed_body["scope"]
  end

  test "Aixle's own apps are signed out on the Security tab, not disconnected on the MCP tab" do
    tokens = sign_in_app
    grant = @user.mcp_auth_grants.active.sole

    get mcp_profile_path
    assert_inertia_props do |props|
      assert_empty props[:mcp][:apps]
      assert_equal [ "Aixle Work" ], props[:mcp][:signedInApps]
    end
    get security_profile_path
    assert_inertia_props { |props| assert_equal [ grant.id ], props[:apps].pluck(:id) }

    delete profile_signed_in_app_path(grant)

    assert_redirected_to security_profile_path
    me(tokens["access_token"])
    assert_response :unauthorized
  end

  test "a company the session does not reach is one step-up away from the consent screen" do
    globex = create(:company, name: "Globex")
    create(:company_membership, user: @user, company: globex, onboarding_state: "completed",
                                onboarding_completed_at: Time.current)
    CompanyAuthPolicy.find_by!(company: globex, identity_provider: IdentityProvider.password).update!(enabled: false)
    sign_in_as(@user)
    post totp_path
    secret = response.parsed_body["secret"]
    post confirm_totp_path, params: { code: ROTP::TOTP.new(secret).now }

    get mcp_oauth_authorize_path(authorize_params)
    step_up_url = nil
    assert_inertia_props do |props|
      assert_equal [ "Acme" ], props[:companies]
      assert_equal [ "Globex" ], props[:excludedCompanies].pluck(:name)
      step_up_url = props[:excludedCompanies].first[:stepUpUrl]
    end

    get step_up_url
    assert_redirected_to step_up_path(company_id: globex.id)
    follow_redirect!
    travel 31.seconds do
      post step_up_path, params: { step_up: { kind: "totp", code: ROTP::TOTP.new(secret).now } }
    end

    assert response.location.start_with?("http://www.example.com/mcp-oauth/authorize?")
    follow_redirect!
    assert_inertia_props { |props| assert_equal %w[Acme Globex], props[:companies] }
  end
end
