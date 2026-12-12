# frozen_string_literal: true

require "test_helper"

# The OAuth engine with a company's own Google client
# (docs/design/google-personal-connections.md §3, §5): the client is the company's, the
# scopes the person's picks among the allowed ones, and the account must be the person's.
class Web::OauthControllerGoogleTest < ActionDispatch::IntegrationTest
  setup do
    resolve_hosts_publicly!
    @cache = ActiveSupport::Cache::MemoryStore.new
    Rails.stubs(:cache).returns(@cache)

    @company = create(:company)
    @user = create(:user, :employee, :onboarding_completed, company: @company, email: "anna@acme.test",
                                                            password: AuthHelper::TEST_PASSWORD)
    @integration = create(:integration, :google_workspace, company: @company)
    @client = @integration.oauth_client
    sign_in_as(@user)
  end

  def connect(presets: %w[mail_read calendar_read])
    post oauth_authorize_path("google"), params: { owner_type: "User", owner_id: @user.id,
                                                   return_to: "/profile/connections", presets: presets }
  end

  def authorize_query
    URI.decode_www_form(URI.parse(response.location).query).to_h
  end

  def id_token(email: "anna@acme.test", aud: @client.client_id)
    JWT.encode({ "iss" => "https://accounts.google.com", "aud" => aud, "sub" => "1055", "email" => email,
                 "email_verified" => true, "hd" => "acme.test", "exp" => 1.hour.from_now.to_i }, nil, "none")
  end

  def stub_token!(email: "anna@acme.test", scope: "openid https://www.googleapis.com/auth/userinfo.email " \
                                                  "https://www.googleapis.com/auth/gmail.readonly")
    stub_request(:post, GoogleWorkspace::TOKEN_ENDPOINT)
      .with(body: hash_including("client_id" => @client.client_id, "client_secret" => "google-secret"))
      .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                 body: { access_token: "ya29.live", refresh_token: "1//rt-live", expires_in: 3599,
                         token_type: "Bearer", scope: scope, id_token: id_token(email: email) }.to_json)
  end

  def callback_with_state_from_connect
    connect
    state = authorize_query.fetch("state")
    get oauth_callback_path, params: { code: "auth-code", state: state }
  end

  test "connecting sends the person to Google with the company's client, their picks and offline access" do
    connect

    assert_response :redirect
    assert response.location.start_with?(GoogleWorkspace::AUTHORIZATION_ENDPOINT)
    query = authorize_query
    assert_equal @client.client_id, query["client_id"]
    assert_equal "openid email https://www.googleapis.com/auth/gmail.readonly " \
                 "https://www.googleapis.com/auth/calendar.readonly", query["scope"]
    assert_equal({ "access_type" => "offline", "prompt" => "consent", "include_granted_scopes" => "true",
                   "login_hint" => "anna@acme.test", "hd" => "acme.test" },
                 query.slice("access_type", "prompt", "include_granted_scopes", "login_hint", "hd"))
    assert_equal "S256", query["code_challenge_method"]
  end

  test "a permission the company does not allow is never asked for" do
    connect(presets: %w[mail_write])

    assert_redirected_to "/profile/connections"
    assert_match(/allows/, flash[:alert])
  end

  test "without personal connections on, Google is not configured" do
    @integration.update!(settings: @integration.settings.merge("personal_connections" => false))

    connect

    assert_equal "This provider is not configured", flash[:alert]
  end

  test "the callback stores the person's connection with the account and the granted scopes" do
    stub_token!

    assert_difference("OauthCredential.count", 1) { callback_with_state_from_connect }

    assert_redirected_to "/profile/connections"
    credential = OauthCredential.find_by!(owner: @user, provider: "google")
    assert_equal @client, credential.oauth_client
    assert_equal [ "ya29.live", "1//rt-live" ], [ credential.access_token, credential.refresh_token ]
    assert_equal "anna@acme.test", credential.account_login
    assert_equal %w[gmail.readonly], GoogleWorkspace.api_scopes(credential.scopes)
  end

  test "another account of the domain stores nothing and says which to connect" do
    stub_token!(email: "boss@acme.test")

    assert_no_difference("OauthCredential.count") { callback_with_state_from_connect }

    assert_match(/anna@acme\.test/, flash[:alert])
  end

  test "a client replaced while the person was at Google gets no grant" do
    stub_token!
    connect
    state = authorize_query.fetch("state")
    @client.destroy!
    create(:oauth_client, :google_workspace, integration: @integration)

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code", state: state }
    end
    assert_match(/changed its Google client/, flash[:alert])
  end

  test "a connect started in a company the person has since left gets no grant" do
    stub_token!
    connect
    state = authorize_query.fetch("state")
    @user.company_memberships.find_by!(company: @company).update_columns(state: "suspended")

    assert_no_difference("OauthCredential.count") do
      get oauth_callback_path, params: { code: "auth-code", state: state }
    end
  end
end
