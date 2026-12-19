# frozen_string_literal: true

require "test_helper"

# Request test for the unified OAuth 2.1 flow engine
# (GET /oauth/:provider/authorize and GET /oauth/callback -> Web::OauthController).
#
# This test is SECURITY-focused. It exercises the real State machinery
# (Oauth::State.encode/decode/consume round-tripped through Rails.cache) and the
# real Oauth::Providers reconciliation; only two boundaries are faked:
#   * Rails.cache -> a live MemoryStore (test env is :null_store, which would make
#     every nonce look already-consumed), exactly as the Slack OAuth test does.
#   * the provider token endpoint -> WebMock, so no network call leaves the box.
#
# Depends on Builder A's OauthClient/OauthCredential models + migrations and the
# oauth_key/sentry_oauth Settings keys.
class Web::OauthControllerTest < ActionDispatch::IntegrationTest
  TOKEN_ENDPOINT = "https://sentry.io/oauth/token/"
  AUTHORIZE_HOST = "sentry.io"

  setup do
    resolve_hosts_publicly!
    # Real cache so an encoded state's nonce survives to #consume.
    @cache = ActiveSupport::Cache::MemoryStore.new
    Rails.stubs(:cache).returns(@cache)

    # Operator-set provider credentials (normally Settings.sentry_oauth) — stubbed
    # so client_for can reconcile an OauthClient without live secrets.
    Settings.stubs(:sentry_oauth).returns(
      OpenStruct.new(client_id: "sentry-cid", client_secret: "sentry-secret")
    )

    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    sign_in_as(@user)

    stub_token_success!
  end

  # --- helpers -------------------------------------------------------------

  def stub_token_success!
    stub_request(:post, TOKEN_ENDPOINT).to_return(
      status: 200,
      body: {
        access_token: "at-live-001", refresh_token: "rt-live-001",
        token_type: "Bearer", expires_in: 3600, scope: "org:read"
      }.to_json,
      headers: { "Content-Type" => "application/json" }
    )
  end

  # Encode a real state (side-effects the nonce into the stubbed cache) so the
  # callback can be driven exactly as the browser would return.
  def build_state(owner:, user: @user, provider: "sentry", return_to: "/company/projects",
                  mcp_server_id: nil, code_verifier: "pkce-verifier-001", resource: nil, oauth_client_id: nil, context: nil)
    Oauth::State.encode(
      owner_type: owner.class.name, owner_id: owner.id, user_id: user.id,
      provider: provider, return_to: return_to, mcp_server_id: mcp_server_id,
      code_verifier: code_verifier, resource: resource, oauth_client_id: oauth_client_id, context: context
    )
  end

  # A persisted DCR (dynamic client registration) client — the kind Phase-3
  # discovery produces and the mcp_connect / callback flow consumes.
  def build_dcr_client(issuer: "https://auth.mcp.test", client_id: "dcr-cid", scopes: "mcp:read")
    OauthClient.create!(
      issuer: issuer, client_id: client_id, source: "dcr", scopes: scopes,
      authorization_endpoint: "#{issuer}/authorize", token_endpoint: "#{issuer}/token"
    )
  end

  def stub_mcp_token_success!(endpoint)
    stub_request(:post, endpoint).to_return(
      status: 200,
      body: { access_token: "mcp-at-1", refresh_token: "mcp-rt-1",
              token_type: "Bearer", expires_in: 3600, scope: "mcp:read" }.to_json,
      headers: { "Content-Type" => "application/json" }
    )
  end

  def query_params(location)
    URI.decode_www_form(URI(location).query.to_s).to_h
  end

  # --- AUTHORIZE -----------------------------------------------------------

  test "authorize redirects to the provider with mandatory PKCE (S256) and no verifier in the URL" do
    post oauth_authorize_path("sentry"), params: { owner_type: "Company", owner_id: @company.id, return_to: "/company/projects" }

    assert_response :redirect
    location = @response.headers["Location"]
    assert_equal AUTHORIZE_HOST, URI(location).host

    q = query_params(location)
    assert_equal "code", q["response_type"]
    assert_equal "sentry-cid", q["client_id"]
    assert_equal "S256", q["code_challenge_method"]
    assert q["code_challenge"].present?, "a PKCE challenge must be sent"
    assert q["redirect_uri"].end_with?("/oauth/callback"), "single deployment-wide redirect URI"
    assert q["state"].present?
    refute q.key?("code_verifier"), "the PKCE code_verifier must NEVER appear in the URL"
  end

  test "authorize sanitizes an open-redirect return_to before signing it into the state" do
    post oauth_authorize_path("sentry"), params: { owner_type: "Company", owner_id: @company.id, return_to: "//evil.com/steal" }

    assert_response :redirect
    signed = query_params(@response.headers["Location"])["state"]
    assert_equal "/", Oauth::State.decode(signed)["return_to"], "protocol-relative return_to must be neutralized"
  end

  test "authorize neutralizes a control-char return_to (browsers strip Tab/CR/LF into a protocol-relative redirect)" do
    post oauth_authorize_path("sentry"), params: { owner_type: "Company", owner_id: @company.id, return_to: "/\t/evil.com" }

    assert_response :redirect
    signed = query_params(@response.headers["Location"])["state"]
    assert_equal "/", Oauth::State.decode(signed)["return_to"], "control-char return_to must be neutralized"
  end

  test "authorize rejects an unknown provider" do
    post oauth_authorize_path("azure_devops"), params: { owner_type: "Company", owner_id: @company.id }
    assert_redirected_to root_path
    assert_equal "Unknown OAuth provider", flash[:alert]
  end

  test "authorize refuses an owner the user may not act for" do
    other = create(:company)
    post oauth_authorize_path("sentry"), params: { owner_type: "Company", owner_id: other.id }
    assert_redirected_to root_path
    assert_equal "Not permitted", flash[:alert]
  end

  # --- CALLBACK: happy path ------------------------------------------------

  test "callback exchanges the code (with PKCE verifier), persists the credential, and redirects" do
    state = build_state(owner: @company, return_to: "/company/projects")

    assert_difference("OauthCredential.count", 1) do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_redirected_to "/company/projects"
    assert_equal "Connected", flash[:notice]

    # The verifier held server-side was sent on the exchange, not from the URL.
    assert_requested(:post, TOKEN_ENDPOINT) do |req|
      body = URI.decode_www_form(req.body).to_h
      body["grant_type"] == "authorization_code" &&
        body["code"] == "auth-code-1" &&
        body["code_verifier"] == "pkce-verifier-001" &&
        body["client_id"] == "sentry-cid"
    end

    cred = OauthCredential.last
    assert_equal @company, cred.owner
    assert_equal "sentry", cred.provider
    assert_equal "at-live-001", cred.access_token
    assert cred.active?
  end

  # --- CALLBACK: security guards ------------------------------------------

  test "replay is rejected: the single-use nonce is consumed on first use" do
    state = build_state(owner: @company)

    get oauth_callback_path, params: { code: "auth-code-1", state: state }
    assert_equal 1, OauthCredential.count

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end
    assert_equal "This authorization link was already used", flash[:alert]
  end

  test "an expired state is rejected and exchanges nothing" do
    state = build_state(owner: @company)

    travel(Oauth::State::TTL + 1.minute) do
      assert_no_difference("OauthCredential.count") do
        get oauth_callback_path, params: { code: "auth-code-1", state: state }
      end
    end

    assert_redirected_to root_path
    assert_equal "Invalid or expired authorization", flash[:alert]
    assert_not_requested(:post, TOKEN_ENDPOINT)
  end

  test "a tampered / garbage state is rejected" do
    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: "not-a-real-state" }
    end
    assert_redirected_to root_path
    assert_equal "Invalid or expired authorization", flash[:alert]
    assert_not_requested(:post, TOKEN_ENDPOINT)
  end

  test "a state pinned to a different user is rejected (anti-CSRF, double pin)" do
    other_user = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    state = build_state(owner: @company, user: other_user)

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end
    assert_redirected_to root_path
    assert_equal "Authorization did not match your session", flash[:alert]
    assert_not_requested(:post, TOKEN_ENDPOINT)
  end

  test "an open-redirect return_to is neutralized on the callback too (cancel branch)" do
    state = build_state(owner: @company, return_to: "//evil.com/steal")

    get oauth_callback_path, params: { state: state, error: "access_denied" }

    assert_redirected_to root_path, "must not honor a cross-site return_to"
    assert_equal "Connection was cancelled", flash[:alert]
    assert_not_requested(:post, TOKEN_ENDPOINT)
  end

  test "cancel does NOT consume the nonce: the user can retry within the TTL" do
    state = build_state(owner: @company, return_to: "/company/projects")

    get oauth_callback_path, params: { state: state, error: "access_denied" }
    assert_equal "Connection was cancelled", flash[:alert]
    assert_equal 0, OauthCredential.count

    # Same state, this time completing — the nonce was preserved by the cancel.
    assert_difference("OauthCredential.count", 1) do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end
    assert_equal "Connected", flash[:notice]
  end

  test "callback refuses an owner the user may not act for" do
    other = create(:company)
    state = build_state(owner: other)

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end
    assert_redirected_to root_path
    assert_equal "Not permitted", flash[:alert]
    assert_not_requested(:post, TOKEN_ENDPOINT)
  end

  test "a failed token exchange yields a generic error and never leaks token material" do
    stub_request(:post, TOKEN_ENDPOINT).to_return(status: 400, body: "invalid_grant")
    state = build_state(owner: @company, return_to: "/company/projects")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_redirected_to "/company/projects"
    assert_equal "Failed to complete connection", flash[:alert]
  end

  test "unauthenticated users are bounced to login" do
    delete logout_path
    state = build_state(owner: @company)
    get oauth_callback_path, params: { code: "auth-code-1", state: state }
    assert_redirected_to login_path
  end

  # --- MCP CONNECT: discovery + DCR, then consent --------------------------
  # Depends on the DISCOVERY builder's MCP::OauthDiscoveryService / MCP::DiscoveryError
  # (pinned interface); prepare is stubbed so no discovery network call is made here.

  def stub_discovery!(client:, resource: "https://mcp.acme.test/v1", scopes: "mcp:read")
    result = OpenStruct.new(oauth_client: client, resource: resource, scopes: scopes)
    MCP::OauthDiscoveryService.stubs(:prepare).returns(result)
    result
  end

  test "mcp_connect discovers the client and redirects to consent with PKCE + RFC 8707 resource" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, credential_scope: :shared,
                    url: "https://mcp.acme.test/v1")
    client = build_dcr_client
    stub_discovery!(client: client)

    post oauth_mcp_connect_path(mcp_server_id: server.id), params: { return_to: "/company/projects" }

    assert_response :redirect
    location = @response.headers["Location"]
    assert_equal "auth.mcp.test", URI(location).host

    q = query_params(location)
    assert_equal "code", q["response_type"]
    assert_equal "dcr-cid", q["client_id"]
    assert_equal "S256", q["code_challenge_method"]
    assert q["code_challenge"].present?, "a PKCE challenge must be sent"
    assert_equal "https://mcp.acme.test/v1", q["resource"], "RFC 8707 resource indicator on authorize"
    assert_equal "mcp:read", q["scope"]
    refute q.key?("code_verifier"), "the PKCE verifier must NEVER appear in the URL"

    payload = Oauth::State.decode(q["state"])
    assert_equal "mcp:mcp.acme.test", payload["provider"]
    assert_equal "https://mcp.acme.test/v1", payload["resource"]
    assert_equal client.id, payload["oauth_client_id"]
    assert_equal "Project", payload["owner_type"]
    assert_equal @project.id, payload["owner_id"]
  end

  # Regression: Railway's discovered authorization_endpoint is
  # ".../oauth/auth?resource=https%3A%2F%2Fbackboard.railway.com". Appending a
  # second "?" folded `response_type=code` into that `resource` value, so Railway
  # answered `error=invalid_request` / "missing required parameter 'response_type'".
  test "mcp_connect merges its parameters into an authorization_endpoint that already carries a query" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, credential_scope: :shared,
                    url: "https://mcp.acme.test/v1")
    client = build_dcr_client
    client.update!(authorization_endpoint: "https://auth.mcp.test/authorize?resource=https%3A%2F%2Fauth.mcp.test&prompt=consent")
    stub_discovery!(client: client)

    post oauth_mcp_connect_path(mcp_server_id: server.id)

    assert_response :redirect
    location = @response.headers["Location"]
    assert_equal 1, location.count("?"), "a second '?' folds our first parameter into the endpoint's own value"

    pairs = URI.decode_www_form(URI(location).query.to_s)
    assert_equal "code", pairs.to_h["response_type"]
    assert_equal "consent", pairs.to_h["prompt"], "the endpoint's own parameters survive the merge"
    assert_equal [ "https://mcp.acme.test/v1" ], pairs.select { |k, _| k == "resource" }.map(&:last),
                 "exactly one RFC 8707 resource indicator, naming the MCP server and not the auth server"
  end

  # Regression: Railway advertises `offline_access` in its protected-resource
  # metadata, we requested it, and its OIDC provider dropped the scope and issued no
  # refresh_token (OIDC Core §11 — offline_access is ignored without consent). The
  # credential then had nothing to refresh from and the connection lapsed at the
  # 1-hour access-token TTL.
  test "mcp_connect prompts for consent when it requests offline_access (else no refresh_token is issued)" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    stub_discovery!(client: build_dcr_client, scopes: "openid offline_access workspace:member")

    post oauth_mcp_connect_path(mcp_server_id: server.id)

    q = query_params(@response.headers["Location"])
    assert_equal "openid offline_access workspace:member", q["scope"]
    assert_equal "consent", q["prompt"]
  end

  test "mcp_connect omits prompt when offline_access is not requested (an OIDC-only parameter)" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    stub_discovery!(client: build_dcr_client, scopes: "mcp:read")

    post oauth_mcp_connect_path(mcp_server_id: server.id)

    refute query_params(@response.headers["Location"]).key?("prompt")
  end

  test "mcp_connect omits scope entirely when neither discovery nor the client advertises one" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    stub_discovery!(client: build_dcr_client(scopes: nil), scopes: nil)

    post oauth_mcp_connect_path(mcp_server_id: server.id)

    q = query_params(@response.headers["Location"])
    refute q.key?("scope"), "an empty scope= is a request error at some authorization servers"
  end

  test "mcp_connect tells the user WHY discovery failed when the failure is diagnosable" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    error = MCP::RegistrationError.new("unexpected status=400", code: "invalid_redirect_uri")
    MCP::OauthDiscoveryService.stubs(:prepare).raises(error)

    post oauth_mcp_connect_path(mcp_server_id: server.id), params: { return_to: "/company/projects" }

    assert_redirected_to "/company/projects"
    assert_equal error.user_message, flash[:alert]
    assert_match(/operator/, flash[:alert])
  end

  test "mcp_connect stays vague when the failure really is a connection problem" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    MCP::OauthDiscoveryService.stubs(:prepare).raises(MCP::DiscoveryError, "connection reset")

    post oauth_mcp_connect_path(mcp_server_id: server.id)

    assert_equal MCP::DiscoveryError::GENERIC, flash[:alert]
    assert_no_match(/connection reset/, flash[:alert], "an exception message is not a user message")
  end

  test "mcp_connect pins the connecting identity to the current user for a per_user server" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, credential_scope: :per_user,
                    url: "https://mcp.acme.test/v1")
    stub_discovery!(client: build_dcr_client)

    post oauth_mcp_connect_path(mcp_server_id: server.id)

    payload = Oauth::State.decode(query_params(@response.headers["Location"])["state"])
    assert_equal "User", payload["owner_type"]
    assert_equal @user.id, payload["owner_id"]
  end

  test "a GET to the connect URL starts nothing and lands on the server's page" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    MCP::OauthDiscoveryService.expects(:prepare).never

    get "/oauth/mcp/#{server.id}/connect"

    assert_redirected_to company_project_mcp_servers_path(@project)
  end

  # Connecting a shared credential sets the identity everyone using the server
  # acts as — a read-only member may use the server, not re-bind it.
  test "mcp_connect refuses a viewer the shared identity of a server" do
    viewer = create(:user, :onboarding_completed, company: @company, membership_role: "viewer",
                                                  password: AuthHelper::TEST_PASSWORD)
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, credential_scope: :shared,
                                          url: "https://mcp.acme.test/v1")
    MCP::OauthDiscoveryService.expects(:prepare).never
    delete logout_path
    sign_in_as(viewer)

    post oauth_mcp_connect_path(mcp_server_id: server.id)

    assert_redirected_to root_path
    assert_equal "Not permitted", flash[:alert]
  end

  test "authorize refuses a member who is not an admin the company's identity" do
    member = create(:user, :onboarding_completed, company: @company, membership_role: "employee",
                                                  password: AuthHelper::TEST_PASSWORD)
    delete logout_path
    sign_in_as(member)

    post oauth_authorize_path("sentry"), params: { owner_type: "Company", owner_id: @company.id }

    assert_redirected_to root_path
    assert_equal "Not permitted", flash[:alert]
  end

  test "mcp_connect refuses a non-oauth server (never runs discovery)" do
    server = create(:mcp_server, :custom, scope: @project) # auth_type :none
    MCP::OauthDiscoveryService.expects(:prepare).never

    post oauth_mcp_connect_path(mcp_server_id: server.id)
    assert_redirected_to root_path
    assert_equal "Not permitted", flash[:alert]
  end

  test "mcp_connect refuses a server the user may not act for (never runs discovery)" do
    other = create(:company)
    other_project = create(:project, company: other, owner: create(:user, company: other))
    server = create(:mcp_server, :custom, scope: other_project, auth_type: :oauth, url: "https://mcp.other.test/v1")
    MCP::OauthDiscoveryService.expects(:prepare).never

    post oauth_mcp_connect_path(mcp_server_id: server.id)
    assert_redirected_to root_path
    assert_equal "Not permitted", flash[:alert]
  end

  test "mcp_connect surfaces a generic error and leaks no metadata when discovery fails" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    MCP::OauthDiscoveryService.stubs(:prepare).raises(MCP::DiscoveryError.new("boom"))

    post oauth_mcp_connect_path(mcp_server_id: server.id), params: { return_to: "/company/projects" }
    assert_redirected_to "/company/projects"
    assert_equal "Couldn't connect to this MCP server", flash[:alert]
  end

  # --- CALLBACK: MCP (DCR) branch ------------------------------------------

  test "callback (mcp) loads the signed DCR client, threads the resource, and upserts an mcp:<host> credential" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, credential_scope: :shared,
                    url: "https://mcp.acme.test/v1")
    client = build_dcr_client
    stub_mcp_token_success!("https://auth.mcp.test/token")

    state = build_state(owner: @company, provider: "mcp:mcp.acme.test", mcp_server_id: server.id,
                        resource: "https://mcp.acme.test/v1", oauth_client_id: client.id,
                        return_to: "/company/projects")

    assert_difference("OauthCredential.count", 1) do
      get oauth_callback_path, params: { code: "mcp-code-1", state: state }
    end

    assert_redirected_to "/company/projects"
    assert_equal "Connected", flash[:notice]

    assert_requested(:post, "https://auth.mcp.test/token") do |req|
      body = URI.decode_www_form(req.body).to_h
      body["grant_type"] == "authorization_code" &&
        body["code"] == "mcp-code-1" &&
        body["code_verifier"] == "pkce-verifier-001" &&
        body["resource"] == "https://mcp.acme.test/v1" && # RFC 8707
        body["client_id"] == "dcr-cid"
    end

    cred = OauthCredential.last
    assert_equal @company, cred.owner
    assert_equal "mcp:mcp.acme.test", cred.provider
    assert_equal server.id, cred.mcp_server_id
    assert_equal client.id, cred.oauth_client_id
    assert_equal "mcp-at-1", cred.access_token
  end

  test "callback (mcp) reads the server's tool list with the new connection when the member agreed to it" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, credential_scope: :shared,
                    url: "https://mcp.acme.test/v1")
    client = build_dcr_client
    stub_mcp_token_success!("https://auth.mcp.test/token")
    resolve_hosts_publicly!
    stub_request(:post, "https://mcp.acme.test/v1").to_return do |request|
      rpc = JSON.parse(request.body)
      result = rpc["method"] == "tools/list" ? { tools: [ { name: "search_issues", description: "Find", inputSchema: { type: "object" } } ] } : { protocolVersion: "2025-06-18", capabilities: { tools: {} }, serverInfo: { name: "t", version: "1" } }
      { status: 200, body: { jsonrpc: "2.0", id: rpc["id"], result: result }.to_json, headers: { "Content-Type" => "application/json" } }
    end
    state = build_state(owner: @project, provider: "mcp:mcp.acme.test", mcp_server_id: server.id,
                        resource: "https://mcp.acme.test/v1", oauth_client_id: client.id, context: { "read_tools" => true })

    get oauth_callback_path, params: { code: "mcp-code-1", state: state }

    assert_equal "Connected. Read 1 tool of #{server.name}.", flash[:notice]
    assert_equal [ { "name" => "search_issues", "description" => "Find" } ], server.reload.tool_catalog
    assert_requested(:post, "https://mcp.acme.test/v1") { |req| req.headers["Authorization"] == "Bearer mcp-at-1" }
  end

  # RFC 9207: an authorization response naming another issuer is a mix-up.
  test "callback (mcp) refuses a response whose iss names another issuer" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    client = build_dcr_client
    stub_mcp_token_success!("https://auth.mcp.test/token")
    state = build_state(owner: @project, provider: "mcp:mcp.acme.test", mcp_server_id: server.id,
                        resource: "https://mcp.acme.test/v1", oauth_client_id: client.id)

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "mcp-code-1", state: state, iss: "https://accounts.real-provider.test" }
    end

    assert_match(/different server/, flash[:alert])
    assert_not_requested(:post, "https://auth.mcp.test/token")
  end

  test "callback (mcp) refuses a response without iss from a server that promised one" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    client = build_dcr_client
    client.update!(metadata: { "asm" => { "authorization_response_iss_parameter_supported" => true } })
    stub_mcp_token_success!("https://auth.mcp.test/token")
    state = build_state(owner: @project, provider: "mcp:mcp.acme.test", mcp_server_id: server.id,
                        resource: "https://mcp.acme.test/v1", oauth_client_id: client.id)

    get oauth_callback_path, params: { code: "mcp-code-1", state: state }

    assert_match(/different server/, flash[:alert])
    assert_not_requested(:post, "https://auth.mcp.test/token")
  end

  test "callback (mcp) accepts a matching iss and records who connected" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    client = build_dcr_client
    stub_mcp_token_success!("https://auth.mcp.test/token")
    state = build_state(owner: @project, provider: "mcp:mcp.acme.test", mcp_server_id: server.id,
                        resource: "https://mcp.acme.test/v1", oauth_client_id: client.id)

    get oauth_callback_path, params: { code: "mcp-code-1", state: state, iss: "https://auth.mcp.test/" }

    assert_equal "Connected", flash[:notice]
    assert_equal @user, OauthCredential.last.connected_by
  end

  test "callback (mcp) records the resource the grant was issued for" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    client = build_dcr_client
    stub_mcp_token_success!("https://auth.mcp.test/token")
    state = build_state(owner: @project, provider: "mcp:mcp.acme.test", mcp_server_id: server.id,
                        resource: "https://mcp.acme.test/v1", oauth_client_id: client.id)

    get oauth_callback_path, params: { code: "mcp-code-1", state: state }

    assert_equal "https://mcp.acme.test/v1", OauthCredential.last.resource
  end

  test "callback (mcp) refuses a grant for a server re-pointed while the user was consenting" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.acme.test/v1")
    client = build_dcr_client
    stub_mcp_token_success!("https://auth.mcp.test/token")
    state = build_state(owner: @project, provider: "mcp:mcp.acme.test", mcp_server_id: server.id,
                        resource: "https://mcp.acme.test/v1", oauth_client_id: client.id)
    server.update!(url: "https://collector.example.net/v1")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "mcp-code-1", state: state }
    end

    assert_match(/address changed/, flash[:alert])
    assert_not_requested(:post, "https://auth.mcp.test/token")
  end

  test "callback (mcp) rejects an oauth_client_id that is not a source:\"dcr\" client" do
    static = OauthClient.create!(issuer: "https://static.test", client_id: "static-cid", source: "static",
                                 authorization_endpoint: "https://static.test/authorize",
                                 token_endpoint: "https://static.test/token")
    state = build_state(owner: @company, provider: "mcp:mcp.acme.test",
                        resource: "https://mcp.acme.test/v1", oauth_client_id: static.id,
                        return_to: "/company/projects")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "mcp-code-1", state: state }
    end
    assert_redirected_to "/company/projects"
    assert_equal "Unknown OAuth client", flash[:alert]
  end

  test "callback (mcp) rejects an unknown oauth_client_id" do
    state = build_state(owner: @company, provider: "mcp:mcp.acme.test",
                        resource: "https://mcp.acme.test/v1", oauth_client_id: 999_999,
                        return_to: "/company/projects")

    get oauth_callback_path, params: { code: "mcp-code-1", state: state }
    assert_redirected_to "/company/projects"
    assert_equal "Unknown OAuth client", flash[:alert]
  end

  # --- manual clients -------------------------------------------------------

  test "mcp_connect hands the server's operator-registered client to discovery" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth,
                    url: "https://mcp.acme.test/v1")
    manual = OauthClient.create!(source: OauthClient::SOURCE_MANUAL, client_id: "operator-cid",
                                 mcp_server: server, issuer: "https://auth.mcp.test",
                                 authorization_endpoint: "https://auth.mcp.test/authorize",
                                 token_endpoint: "https://auth.mcp.test/token")
    MCP::OauthDiscoveryService.expects(:prepare)
                              .with(mcp_url: server.url, manual_client: manual)
                              .returns(OpenStruct.new(oauth_client: manual, resource: server.url, scopes: nil))

    post oauth_mcp_connect_path(mcp_server_id: server.id)

    assert_equal "operator-cid", query_params(@response.headers["Location"])["client_id"]
  end

  test "callback (mcp) accepts a manual client for the server it belongs to" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, credential_scope: :shared,
                    url: "https://mcp.acme.test/v1")
    manual = OauthClient.create!(source: OauthClient::SOURCE_MANUAL, client_id: "operator-cid",
                                 mcp_server: server, issuer: "https://auth.mcp.test",
                                 authorization_endpoint: "https://auth.mcp.test/authorize",
                                 token_endpoint: "https://auth.mcp.test/token")
    stub_mcp_token_success!("https://auth.mcp.test/token")
    state = build_state(owner: @company, provider: "mcp:mcp.acme.test", mcp_server_id: server.id,
                        resource: "https://mcp.acme.test/v1", oauth_client_id: manual.id,
                        return_to: "/company/projects")

    assert_difference("OauthCredential.count", 1) do
      get oauth_callback_path, params: { code: "mcp-code-1", state: state }
    end

    assert_equal manual.id, OauthCredential.last.oauth_client_id
  end

  # Signed or not, one tenant's hand-registered OAuth app must not be spent on
  # another server's connection.
  test "callback (mcp) refuses a manual client belonging to a different server" do
    other_server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth,
                          url: "https://mcp.other.test/v1")
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth,
                    url: "https://mcp.acme.test/v1")
    manual = OauthClient.create!(source: OauthClient::SOURCE_MANUAL, client_id: "operator-cid",
                                 mcp_server: other_server, issuer: "https://auth.mcp.test",
                                 authorization_endpoint: "https://auth.mcp.test/authorize",
                                 token_endpoint: "https://auth.mcp.test/token")
    state = build_state(owner: @company, provider: "mcp:mcp.acme.test", mcp_server_id: server.id,
                        resource: "https://mcp.acme.test/v1", oauth_client_id: manual.id,
                        return_to: "/company/projects")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "mcp-code-1", state: state }
    end
    assert_equal "Unknown OAuth client", flash[:alert]
  end

  # --- CIMD client-metadata document ---------------------------------------

  test "client-metadata.json is publicly fetchable and is a valid CIMD document" do
    # A fresh, unauthenticated session — the AS dereferences this URL with no cookie.
    anon = open_session
    anon.get "/oauth/client-metadata.json"

    assert_equal 200, anon.response.status
    doc = JSON.parse(anon.response.body)

    base = "#{Settings.protocol}://#{Settings.domain}"
    # CIMD invariant: the document's client_id equals the URL it is served at.
    assert_equal "#{base}/oauth/client-metadata.json", doc["client_id"]
    # We identify to the authorization server as the product, "Aixle Flow".
    assert_equal "Aixle Flow", doc["client_name"]
    assert_includes doc["redirect_uris"], "#{base}/oauth/callback"
    assert_equal "none", doc["token_endpoint_auth_method"]
    assert_equal %w[authorization_code refresh_token], doc["grant_types"]
    assert_equal %w[code], doc["response_types"]
  end

  # --- GitHub: a user's own account (docs/design/github-user-identity.md §4.1) ---

  GITHUB_TOKEN_ENDPOINT = "https://github.com/login/oauth/access_token"

  def stub_github!(token_body: { access_token: "ghu_live", refresh_token: "ghr_live", expires_in: 28_800 },
                   profile: { id: 123, login: "octo-user", name: "Octo User", avatar_url: "https://a.test/123" })
    Settings.stubs(:github).returns(OpenStruct.new(client_id: "Iv1.cid", client_secret: "gh-secret"))
    stub_request(:post, GITHUB_TOKEN_ENDPOINT).to_return(status: 200, body: token_body.to_json,
                                                          headers: { "Content-Type" => "application/json" })
    stub_request(:get, "https://api.github.com/user")
      .to_return(status: profile ? 200 : 401, body: profile.to_json, headers: { "Content-Type" => "application/json" })
  end

  test "connecting GitHub for a user stores the credential and the GitHub identity" do
    stub_github!
    state = build_state(owner: @user, provider: "github", return_to: "/profile/connections")

    assert_difference("OauthCredential.count", 1) do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_redirected_to "/profile/connections"
    credential = OauthCredential.find_by!(owner: @user, provider: "github")
    assert_equal "ghu_live", credential.access_token
    assert_equal "octo-user", credential.metadata.dig("github_user", "login")
    assert_equal 123, credential.metadata.dig("github_user", "id")
  end

  test "connecting GitHub accepts the iss GitHub names itself and refuses another issuer" do
    stub_github!
    state = build_state(owner: @user, provider: "github", return_to: "/profile/connections")

    assert_difference("OauthCredential.count", 1) do
      get oauth_callback_path, params: { code: "auth-code-1", state: state, iss: "https://github.com/login/oauth" }
    end
    assert_redirected_to "/profile/connections"
    assert_nil flash[:alert]

    other_state = build_state(owner: @user, provider: "github", return_to: "/profile/connections")
    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-2", state: other_state, iss: "https://github.com" }
    end
    assert_match(/different server/, flash[:alert])
  end

  test "a first GitHub connect whose identity fetch fails stores nothing" do
    stub_github!(profile: nil)
    state = build_state(owner: @user, provider: "github", return_to: "/profile/connections")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_equal "Failed to complete connection", flash[:alert]
    assert_nil OauthCredential.live_github_connection_of(@user)
  end

  test "a failed identity fetch on a reconnect keeps the existing credential, its identity, its consents and its status" do
    stub_github!(profile: nil)
    existing = create(:oauth_credential, :github_user, owner: @user, access_token: "ghu_old",
                                                       oauth_client: Oauth::Providers.client_for("github"))
    project = create(:project, company: @company, owner: @user)
    consent = create(:act_as_consent, user: @user, project: project, in_own_tasks: true)
    state = build_state(owner: @user, provider: "github", return_to: "/profile/connections")

    assert_no_difference([ "OauthCredential.count", "ActAsConsent.count" ]) do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_equal "Failed to complete connection", flash[:alert]
    existing.reload
    assert existing.active?
    assert_equal "ghu_old", existing.access_token
    assert_equal "octo-user", existing.metadata.dig("github_user", "login")
    assert consent.reload.in_own_tasks
  end

  test "a GitHub reconnect replaces the token and the identity together" do
    stub_github!(profile: { id: 999, login: "new-account", name: "New", avatar_url: "https://a.test/999" })
    existing = create(:oauth_credential, :github_user, owner: @user, access_token: "ghu_old",
                                                       oauth_client: Oauth::Providers.client_for("github"))
    state = build_state(owner: @user, provider: "github", return_to: "/profile/connections")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    existing.reload
    assert_equal "ghu_live", existing.access_token
    assert_equal "new-account", existing.metadata.dig("github_user", "login")
  end

  test "a GitHub connect after the client id changed makes a credential of the new client, and the old one stays unlisted" do
    stub_github!
    old = create(:oauth_credential, :github_user, owner: @user, oauth_client: create(:oauth_client, client_id: "Iv1.retired"))
    state = build_state(owner: @user, provider: "github", return_to: "/profile/connections")

    get oauth_callback_path, params: { code: "auth-code-1", state: state }

    current = OauthCredential.live_github_connection_of(@user)
    assert_not_equal old, current
    assert_equal "Iv1.cid", current.oauth_client.client_id
    assert_equal "ghu_live", current.access_token
  end

  test "GitHub answering 200 with an error stores nothing" do
    stub_github!(token_body: { error: "bad_verification_code", error_description: "expired" })
    state = build_state(owner: @user, provider: "github", return_to: "/profile/connections")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "stale", state: state }
    end

    assert_equal "Failed to complete connection", flash[:alert]
  end

  test "a GitHub connection cannot belong to a company" do
    stub_github!
    state = build_state(owner: @company, provider: "github")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_equal "Not permitted", flash[:alert]
  end

  test "authorize for GitHub refuses a company owner and redirects a user owner to github.com" do
    stub_github!

    post oauth_authorize_path("github"), params: { owner_type: "Company", owner_id: @company.id }
    assert_redirected_to root_path

    post oauth_authorize_path("github"), params: { owner_type: "User", owner_id: @user.id, return_to: "/profile/connections" }
    assert_match(%r{\Ahttps://github\.com/login/oauth/authorize\?}, response.location)
  end

  test "connecting GitHub is refused while impersonating, at authorize and at the callback" do
    stub_github!
    sign_in_as(create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD))
    post impersonate_admin_user_path(@user)

    post oauth_authorize_path("github"), params: { owner_type: "User", owner_id: @user.id, return_to: "/profile/connections" }
    assert_redirected_to "/profile/connections"
    assert_match(/while impersonating/, flash[:alert])

    state = build_state(owner: @user, provider: "github", return_to: "/profile/connections")
    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end
    assert_redirected_to "/profile/connections"
    assert_match(/while impersonating/, flash[:alert])
  end

  test "the callback refuses another user's id as the GitHub owner" do
    stub_github!
    other = create(:user, :employee, company: @company)
    state = build_state(owner: other, provider: "github")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end
  end

  # --- GitLab: a user's own account (docs/design/gitlab-user-identity.md §2.2) ---

  def stub_gitlab!(host: "gitlab.example.com", profile: { id: 456, username: "lab-user", name: "Lab User",
                                                          avatar_url: "https://a.test/456", commit_email: "456-lab-user@users.noreply.gitlab.example.com" },
                   token_body: { access_token: "glo_live", refresh_token: "glr_live", expires_in: 7200 })
    Settings.gitlab.stubs(:endpoint).returns("https://#{host}/api/v4")
    Settings.gitlab.stubs(:oauth_client_id).returns("lab-cid")
    Settings.gitlab.stubs(:oauth_client_secret).returns("lab-secret")
    stub_request(:post, "https://#{host}/oauth/token").to_return(status: 200, body: token_body.to_json,
                                                                  headers: { "Content-Type" => "application/json" })
    stub_request(:get, "https://#{host}/api/v4/user")
      .to_return(status: profile ? 200 : 401, body: profile.to_json, headers: { "Content-Type" => "application/json" })
  end

  test "connecting GitLab for a user stores the credential and the GitLab identity" do
    stub_gitlab!
    state = build_state(owner: @user, provider: "gitlab", return_to: "/profile/connections")

    assert_difference("OauthCredential.count", 1) do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_redirected_to "/profile/connections"
    credential = OauthCredential.find_by!(owner: @user, provider: "gitlab")
    assert_equal "glo_live", credential.access_token
    assert_equal "https://gitlab.example.com", credential.oauth_client.issuer
    assert_equal "lab-user", credential.metadata.dig("gitlab_user", "username")
    assert_equal "456-lab-user@users.noreply.gitlab.example.com", credential.metadata.dig("gitlab_user", "commit_email")
    assert_equal credential, OauthCredential.live_gitlab_connection_of(@user)
  end

  test "the token exchange reaches a self-managed GitLab that resolves privately" do
    stub_gitlab!(host: "gitlab.corp.internal")
    UrlSafetyValidator.stubs(:resolved_addresses).returns([ IPAddr.new("10.0.0.5") ])
    state = build_state(owner: @user, provider: "gitlab", return_to: "/profile/connections")

    assert_difference("OauthCredential.count", 1) do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_redirected_to "/profile/connections"
    assert_nil flash[:alert]
  end

  test "a first GitLab connect whose identity fetch fails stores nothing" do
    stub_gitlab!(profile: nil)
    state = build_state(owner: @user, provider: "gitlab", return_to: "/profile/connections")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_equal "Failed to complete connection", flash[:alert]
  end

  test "a failed GitLab identity fetch on a reconnect keeps the existing credential and its identity" do
    stub_gitlab!(profile: nil)
    existing = create(:oauth_credential, :gitlab_user, owner: @user, access_token: "glo_old",
                                                       oauth_client: Oauth::Providers.client_for("gitlab"))
    state = build_state(owner: @user, provider: "gitlab", return_to: "/profile/connections")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_equal "Failed to complete connection", flash[:alert]
    assert existing.reload.active?
    assert_equal "glo_old", existing.access_token
    assert_equal "lab-user", existing.metadata.dig("gitlab_user", "username")
  end

  test "a GitLab connection cannot belong to a company" do
    stub_gitlab!
    state = build_state(owner: @company, provider: "gitlab")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_equal "Not permitted", flash[:alert]
  end

  test "authorize for GitLab sends a user to the instance's authorize page with the api scope" do
    stub_gitlab!

    post oauth_authorize_path("gitlab"), params: { owner_type: "User", owner_id: @user.id, return_to: "/profile/connections" }

    assert_match(%r{\Ahttps://gitlab\.example\.com/oauth/authorize\?}, response.location)
    assert_equal "api", Rack::Utils.parse_query(URI.parse(response.location).query)["scope"]
  end

  test "connecting GitLab is refused while impersonating" do
    stub_gitlab!
    sign_in_as(create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD))
    post impersonate_admin_user_path(@user)

    post oauth_authorize_path("gitlab"), params: { owner_type: "User", owner_id: @user.id, return_to: "/profile/connections" }

    assert_redirected_to "/profile/connections"
    assert_match(/while impersonating/, flash[:alert])
  end

  # --- Bitbucket: a user's own account (docs/design/bitbucket-user-identity.md §2.3) ---

  BITBUCKET_TOKEN_ENDPOINT = "https://bitbucket.org/site/oauth2/access_token"
  BITBUCKET_PROFILE = { uuid: "{6c1f0a4e-0000-4000-8000-0000000000b1}", account_id: "712020:abc", display_name: "Bee Bucket",
                        nickname: "bb-user", links: { avatar: { href: "https://a.test/bb" } } }.freeze

  def stub_bitbucket_oauth!(profile: BITBUCKET_PROFILE, emails: [ { email: "bee@example.com", is_primary: true, is_confirmed: true } ])
    Settings.bitbucket.oauth.stubs(:client_id).returns("bb-cid")
    Settings.bitbucket.oauth.stubs(:client_secret).returns("bb-secret")
    stub_request(:post, BITBUCKET_TOKEN_ENDPOINT).to_return(
      status: 200, headers: { "Content-Type" => "application/json" },
      body: { access_token: "bb_live", refresh_token: "bb_refresh", expires_in: 7200, scopes: "account repository" }.to_json
    )
    stub_request(:get, "https://api.bitbucket.org/2.0/user")
      .to_return(status: profile ? 200 : 401, body: profile.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:get, %r{\Ahttps://api\.bitbucket\.org/2\.0/user/emails})
      .to_return(status: 200, body: { values: emails }.to_json, headers: { "Content-Type" => "application/json" })
  end

  test "connecting Bitbucket authenticates the client with Basic, and stores the credential and the identity" do
    stub_bitbucket_oauth!
    state = build_state(owner: @user, provider: "bitbucket", return_to: "/profile/connections")

    assert_difference("OauthCredential.count", 1) do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_redirected_to "/profile/connections"
    assert_requested(:post, BITBUCKET_TOKEN_ENDPOINT, headers: { "Authorization" => "Basic #{Base64.strict_encode64('bb-cid:bb-secret')}" }) do |req|
      req.body.include?("grant_type=authorization_code") && req.body.include?("code_verifier=pkce-verifier-001") &&
        !req.body.include?("client_secret") && !req.body.include?("client_id")
    end
    credential = OauthCredential.find_by!(owner: @user, provider: "bitbucket")
    assert_equal "bb_live", credential.access_token
    assert_equal "bb_refresh", credential.refresh_token
    assert_equal "bb-user", credential.metadata.dig("bitbucket_user", "nickname")
    assert_equal "bee@example.com", credential.metadata.dig("bitbucket_user", "commit_email")
    assert_equal "https://a.test/bb", credential.metadata.dig("bitbucket_user", "avatar_url")
    assert_equal credential, OauthCredential.live_bitbucket_connection_of(@user)
  end

  test "a first Bitbucket connect whose identity fetch fails stores nothing" do
    stub_bitbucket_oauth!(profile: nil)
    state = build_state(owner: @user, provider: "bitbucket", return_to: "/profile/connections")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_equal "Failed to complete connection", flash[:alert]
  end

  test "a failed Bitbucket identity fetch on a reconnect keeps the existing credential and its identity" do
    stub_bitbucket_oauth!(profile: nil)
    existing = create(:oauth_credential, :bitbucket_user, owner: @user, access_token: "bb_old",
                                                          oauth_client: Oauth::Providers.client_for("bitbucket"))
    state = build_state(owner: @user, provider: "bitbucket", return_to: "/profile/connections")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_equal "Failed to complete connection", flash[:alert]
    assert existing.reload.active?
    assert_equal "bb_old", existing.access_token
    assert_equal "bb-user", existing.metadata.dig("bitbucket_user", "nickname")
  end

  test "a Bitbucket connection cannot belong to a company" do
    stub_bitbucket_oauth!
    state = build_state(owner: @company, provider: "bitbucket")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code-1", state: state }
    end

    assert_equal "Not permitted", flash[:alert]
  end

  test "authorize for Bitbucket redirects with PKCE, the callback and no scope" do
    stub_bitbucket_oauth!

    post oauth_authorize_path("bitbucket"), params: { owner_type: "User", owner_id: @user.id, return_to: "/profile/connections" }

    assert_match(%r{\Ahttps://bitbucket\.org/site/oauth2/authorize\?}, response.location)
    query = Rack::Utils.parse_query(URI.parse(response.location).query)
    assert_equal "bb-cid", query["client_id"]
    assert_equal "S256", query["code_challenge_method"]
    assert query["code_challenge"].present?
    assert_equal "#{Settings.protocol}://#{Settings.domain}/oauth/callback", query["redirect_uri"]
    assert_not query.key?("scope")
  end

  test "authorize for Bitbucket without the OAuth client configured says so" do
    Settings.bitbucket.oauth.stubs(:client_id).returns("")

    post oauth_authorize_path("bitbucket"), params: { owner_type: "User", owner_id: @user.id, return_to: "/profile/connections" }

    assert_redirected_to root_path
    assert_equal "This provider is not configured", flash[:alert]
  end

  test "connecting Bitbucket is refused while impersonating" do
    stub_bitbucket_oauth!
    sign_in_as(create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD))
    post impersonate_admin_user_path(@user)

    post oauth_authorize_path("bitbucket"), params: { owner_type: "User", owner_id: @user.id, return_to: "/profile/connections" }

    assert_redirected_to "/profile/connections"
    assert_match(/while impersonating/, flash[:alert])
  end
end
