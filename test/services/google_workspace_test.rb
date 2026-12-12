# frozen_string_literal: true

require "test_helper"

class GoogleWorkspaceTest < ActiveSupport::TestCase
  CLIENT_ID = "123456-abc.apps.googleusercontent.com"

  setup do
    resolve_hosts_publicly!
    @company = create(:company)
    @admin = create(:user, :admin, company: @company)
    @revocations = stub_request(:post, GoogleWorkspace::REVOCATION_ENDPOINT).to_return(status: 200, body: "")
  end

  def save!(**overrides)
    GoogleWorkspace.save!(**{ company: @company, actor: @admin, client_id: CLIENT_ID, client_secret: "s3cret",
                              personal_connections: true, presets: %w[mail_read calendar_read] }.merge(overrides))
  end

  test "save! stores the company's client with Google's endpoints and the personal-connection settings" do
    integration = save!

    client = GoogleWorkspace.client_for(@company)
    assert_equal integration, client.integration
    assert_equal [ CLIENT_ID, "s3cret", "manual" ], [ client.client_id, client.client_secret, client.source ]
    assert_equal GoogleWorkspace::TOKEN_ENDPOINT, client.token_endpoint
    assert_nil integration.project_id
    assert GoogleWorkspace.personal_connections?(@company)
    assert_equal %w[mail_read calendar_read], GoogleWorkspace.allowed_presets(@company).map(&:key)
    assert_equal "google_workspace_saved", Audit.where(auditable: integration).sole.action
  end

  test "save! refuses a client id that is not Google's, and a first client without its secret" do
    error = assert_raises(GoogleWorkspace::Error) { save!(client_id: "not-a-client") }
    assert_match(/apps\.googleusercontent\.com/, error.message)

    assert_raises(GoogleWorkspace::Error) { save!(client_secret: "") }
    assert_nil GoogleWorkspace.integration_for(@company)
  end

  test "a blank secret keeps the stored one" do
    save!
    save!(client_secret: "", personal_connections: false)

    assert_equal "s3cret", GoogleWorkspace.client_for(@company).client_secret
    assert_not GoogleWorkspace.personal_connections?(@company)
  end

  test "a new client id replaces the client and ends every connection made through the old one" do
    save!
    person = create(:user, :employee, company: @company)
    old = create(:oauth_credential, :google_user, owner: person, oauth_client: GoogleWorkspace.client_for(@company))

    save!(client_id: "999-new.apps.googleusercontent.com", client_secret: "other")

    assert_not OauthCredential.exists?(old.id)
    assert_requested @revocations, times: 1
    assert_equal "999-new.apps.googleusercontent.com", GoogleWorkspace.client_for(@company).client_id
  end

  test "scopes_for asks for the identity scopes and the picked presets the company allows" do
    save!(presets: %w[mail_read meetings_read])

    assert_equal [ "openid", "email", "https://www.googleapis.com/auth/gmail.readonly" ],
                 GoogleWorkspace.scopes_for(@company, %w[mail_read mail_write])
    assert_raises(Oauth::Refusal) { GoogleWorkspace.scopes_for(@company, %w[mail_write]) }
  end

  test "without stored presets only the read presets are allowed" do
    create(:integration, :google_workspace, company: @company, settings: { "personal_connections" => true })

    assert_equal %w[mail_read calendar_read meetings_read], GoogleWorkspace.allowed_presets(@company).map(&:key)
  end

  test "presets_granted names the presets whose every scope was granted" do
    granted = "openid https://www.googleapis.com/auth/userinfo.email https://www.googleapis.com/auth/gmail.readonly " \
              "https://www.googleapis.com/auth/meetings.space.readonly"

    assert_equal %w[mail_read meetings_read], GoogleWorkspace.presets_granted(granted)
    assert_equal %w[gmail.readonly meetings.space.readonly], GoogleWorkspace.api_scopes(granted)
  end

  test "remove! revokes every connection at Google and deletes the client" do
    integration = create(:integration, :google_workspace, company: @company)
    person = create(:user, :employee, company: @company)
    credential = create(:oauth_credential, :google_user, owner: person, oauth_client: integration.oauth_client)

    GoogleWorkspace.remove!(company: @company, actor: @admin)

    assert_not Integration.exists?(integration.id)
    assert_not OauthCredential.exists?(credential.id)
    assert_requested(:post, GoogleWorkspace::REVOCATION_ENDPOINT) { |req| req.body.include?("token=#{credential.refresh_token}") }
  end

  test "remove_connection! ends one person's connection on the company's client only" do
    integration = create(:integration, :google_workspace, company: @company)
    person = create(:user, :employee, company: @company)
    credential = create(:oauth_credential, :google_user, owner: person, oauth_client: integration.oauth_client)
    elsewhere = create(:integration, :google_workspace, company: create(:company))
    other = create(:oauth_credential, :google_user, owner: person, oauth_client: elsewhere.oauth_client)

    assert_raises(ActiveRecord::RecordNotFound) do
      GoogleWorkspace.remove_connection!(company: @company, credential_id: other.id, actor: @admin)
    end
    GoogleWorkspace.remove_connection!(company: @company, credential_id: credential.id, actor: @admin)

    assert_not OauthCredential.exists?(credential.id)
    assert OauthCredential.exists?(other.id)
  end
end
