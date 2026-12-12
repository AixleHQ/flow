# frozen_string_literal: true

require "test_helper"

# Company settings → Google Workspace (docs/design/google-personal-connections.md §7).
class Web::Company::GoogleWorkspacesControllerTest < ActionDispatch::IntegrationTest
  CLIENT_ID = "123456-abc.apps.googleusercontent.com"

  setup do
    resolve_hosts_publicly!
    @company = create(:company)
    @admin = create(:user, :onboarding_completed, company: @company, membership_role: "admin",
                           password: AuthHelper::TEST_PASSWORD, password_confirmation: AuthHelper::TEST_PASSWORD)
    @member = create(:user, :onboarding_completed, company: @company,
                            password: AuthHelper::TEST_PASSWORD, password_confirmation: AuthHelper::TEST_PASSWORD)
  end

  def json_patch(body)
    patch company_settings_google_workspace_path, params: body.to_json,
                                                  headers: { "Content-Type" => "application/json" }
  end

  test "an admin sees the callback to paste, every preset with the read ones allowed, and no client yet" do
    sign_in_as(@admin)

    get company_settings_google_workspace_path

    assert_inertia_page "Company/Settings/GoogleWorkspacePage"
    props = inertia.props
    assert_equal "#{Settings.protocol}://#{Settings.domain}/oauth/callback", props[:callbackUrl]
    assert_nil props[:client]
    assert_equal %w[mail_read calendar_read meetings_read],
                 props[:presets].select { |preset| preset[:allowed] }.pluck(:key)
    assert_equal %w[mail_write calendar_write], props[:presets].select { |preset| preset[:writes] }.pluck(:key)
  end

  test "an ordinary member cannot open it" do
    sign_in_as(@member)

    get company_settings_google_workspace_path

    assert_redirected_to root_path
  end

  test "saving stores the client and the settings, and the page shows the client without its secret" do
    sign_in_as(@admin)

    json_patch(client_id: CLIENT_ID, client_secret: "s3cret", personal_connections: true, presets: %w[mail_read])

    assert_redirected_to company_settings_google_workspace_path
    assert GoogleWorkspace.personal_connections?(@company)
    get company_settings_google_workspace_path
    assert_equal({ "clientId" => CLIENT_ID }, inertia.props[:client].to_h.stringify_keys)
    assert_not_includes response.body, "s3cret"
  end

  test "a client id that is not Google's comes back as an error" do
    sign_in_as(@admin)

    json_patch(client_id: "nope", client_secret: "s3cret", personal_connections: true, presets: [])

    assert_redirected_to company_settings_google_workspace_path
    assert_nil GoogleWorkspace.integration_for(@company)
  end

  test "an admin sees who connected and can remove a connection" do
    revocation = stub_request(:post, GoogleWorkspace::REVOCATION_ENDPOINT).to_return(status: 200, body: "")
    integration = create(:integration, :google_workspace, company: @company)
    credential = create(:oauth_credential, :google_user, owner: @member, oauth_client: integration.oauth_client)
    sign_in_as(@admin)

    get company_settings_google_workspace_path
    assert_equal [ [ @member.name, credential.account_login, %w[mail_read calendar_read] ] ],
                 inertia.props[:connections].map { |row| [ row[:name], row[:account], row[:permissions] ] }

    delete company_settings_google_workspace_connection_path(credential.id)

    assert_redirected_to company_settings_google_workspace_path
    assert_not OauthCredential.exists?(credential.id)
    assert_requested revocation
  end

  test "removing the client ends every connection" do
    stub_request(:post, GoogleWorkspace::REVOCATION_ENDPOINT).to_return(status: 200, body: "")
    integration = create(:integration, :google_workspace, company: @company)
    create(:oauth_credential, :google_user, owner: @member, oauth_client: integration.oauth_client)
    sign_in_as(@admin)

    delete company_settings_google_workspace_path

    assert_redirected_to company_settings_google_workspace_path
    assert_nil GoogleWorkspace.integration_for(@company)
    assert_equal 0, OauthCredential.where(provider: "google").count
  end
end
