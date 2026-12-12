# frozen_string_literal: true

require "test_helper"

class GoogleWorkspace::UserConnectionTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    resolve_hosts_publicly!
    @company = create(:company)
    @user = create(:user, :employee, company: @company, email: "anna@acme.test")
    @project = create(:project, company: @company, owner: create(:user, :admin, company: @company))
    @integration = create(:integration, :google_workspace, company: @company)
    @client = @integration.oauth_client
  end

  def id_token(**claims)
    JWT.encode({ "iss" => "https://accounts.google.com", "aud" => @client.client_id, "sub" => "1055",
                 "email" => "anna@acme.test", "email_verified" => true, "hd" => "acme.test",
                 "exp" => 1.hour.from_now.to_i }.merge(claims.transform_keys(&:to_s)), nil, "none")
  end

  def identity(**claims)
    GoogleWorkspace::UserConnection.fetch_identity({ "id_token" => id_token(**claims) }, @user, @client)
  end

  test "the identity is the person's own address, from the ID token Google returned" do
    assert_equal({ "sub" => "1055", "email" => "anna@acme.test", "hd" => "acme.test" },
                 identity(email: "Anna@Acme.test").except("fetched_at"))
  end

  test "another account of the domain is refused, naming the address to connect" do
    error = assert_raises(Oauth::Refusal) { identity(email: "boss@acme.test") }

    assert_match(/anna@acme\.test/, error.message)
  end

  test "an account outside a Workspace domain or unconfirmed is refused" do
    assert_raises(Oauth::Refusal) { identity(hd: nil) }
    assert_raises(Oauth::Refusal) { identity(email_verified: false) }
  end

  test "a token minted for another client or issuer, or expired, fails the connection" do
    assert_raises(Oauth::TokenExchangeError) { identity(aud: "someone-else.apps.googleusercontent.com") }
    assert_raises(Oauth::TokenExchangeError) { identity(iss: "https://evil.test") }
    assert_raises(Oauth::TokenExchangeError) { identity(exp: 1.minute.ago.to_i) }
    assert_raises(Oauth::TokenExchangeError) do
      GoogleWorkspace::UserConnection.fetch_identity({}, @user, @client)
    end
  end

  test "authorize_params ask for offline access, a fresh consent and the person's account" do
    assert_equal({ access_type: "offline", prompt: "consent", include_granted_scopes: "true",
                   login_hint: "anna@acme.test", hd: "acme.test" },
                 GoogleWorkspace::UserConnection.authorize_params(@user))
  end

  test "disconnect! revokes the refresh token at Google and drops the person's Google consents here" do
    credential = create(:oauth_credential, :google_user, owner: @user, oauth_client: @client)
    revocation = stub_request(:post, GoogleWorkspace::REVOCATION_ENDPOINT)
                 .with(body: hash_including("token" => credential.refresh_token)).to_return(status: 200, body: "")
    create(:act_as_consent, user: @user, project: @project, provider: "google", in_own_tasks: true)
    github = create(:act_as_consent, user: @user, project: @project, provider: "github", in_own_tasks: true)

    GoogleWorkspace::UserConnection.disconnect!(@user, @company)

    assert_not OauthCredential.exists?(credential.id)
    assert_equal [ github ], ActAsConsent.where(user: @user).to_a
    assert_requested revocation
  end

  test "a failed revocation still deletes the connection" do
    stub_request(:post, GoogleWorkspace::REVOCATION_ENDPOINT).to_return(status: 400, body: "")
    credential = create(:oauth_credential, :google_user, owner: @user, oauth_client: @client)

    GoogleWorkspace::UserConnection.disconnect!(@user, @company)

    assert_not OauthCredential.exists?(credential.id)
  end

  test "a connection counts only on the company's current client" do
    credential = create(:oauth_credential, :google_user, owner: @user, oauth_client: @client)
    elsewhere = create(:integration, :google_workspace, company: create(:company))
    create(:oauth_credential, :google_user, owner: @user, oauth_client: elsewhere.oauth_client)

    assert_equal credential, GoogleWorkspace::UserConnection.latest_connection_of(@user, @company)
    assert_nil GoogleWorkspace::UserConnection.latest_connection_of(@user, create(:company))
  end

  test "a revoked membership drops the person's connections through that company's client" do
    stub_request(:post, GoogleWorkspace::REVOCATION_ENDPOINT).to_return(status: 200, body: "")
    credential = create(:oauth_credential, :google_user, owner: @user, oauth_client: @client)
    membership = @user.company_memberships.find_by!(company: @company)

    assert_enqueued_with(job: GoogleWorkspace::DropConnectionsJob, args: [ @user.id, @company.id ]) do
      membership.update!(state: "revoked")
    end
    perform_enqueued_jobs(only: GoogleWorkspace::DropConnectionsJob)

    assert_not OauthCredential.exists?(credential.id)
  end
end
