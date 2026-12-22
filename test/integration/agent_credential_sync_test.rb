# frozen_string_literal: true

require "test_helper"

# The in-container watcher posts here as soon as the CLI rotates its token, so the stored
# credential stops being the stale copy — which is what makes a container that dies without
# cleanup survivable.
class AgentCredentialSyncTest < ActionDispatch::IntegrationTest
  PATH = "/agents/credentials"
  CREDENTIALS_FILE = "/home/claude/.claude/.credentials.json"

  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @session = create(:terminal_session, :running, user: @user, project: @project,
                                                   company_id: @company.id, agent_type: "claude_code",
                                                   session_type: "agent_session")
    @credential = AgentCredential.from_artifacts(@user.id, @company.id, "claude_code", {
      "claudeAiOauth" => { "accessToken" => "at-old", "refreshToken" => "rt-old",
                           "expiresAt" => (1.hour.from_now.to_f * 1000).to_i }
    })
  end

  def headers(key: Agents::SessionKey.generate(@session), session_id: @session.id)
    { "X-Session-Id" => session_id.to_s, "X-Agent-Key" => key, "CONTENT_TYPE" => "application/json" }
  end

  def rotated_body(access_token: "at-new", refresh_token: "rt-new", expires_at: 8.hours.from_now)
    {
      files: {
        CREDENTIALS_FILE => {
          claudeAiOauth: { accessToken: access_token, refreshToken: refresh_token,
                           expiresAt: (expires_at.to_f * 1000).to_i }
        }.to_json
      }
    }.to_json
  end

  # == auth ==

  test "rejects a request with no key" do
    post PATH, params: rotated_body, headers: { "X-Session-Id" => @session.id.to_s, "CONTENT_TYPE" => "application/json" }

    assert_response :unauthorized
  end

  test "rejects a wrong key" do
    post PATH, params: rotated_body, headers: headers(key: "nope")

    assert_response :unauthorized
  end

  test "rejects an unknown session" do
    post PATH, params: rotated_body, headers: headers(session_id: 0, key: "whatever")

    assert_response :unauthorized
  end

  # A finished session must not be able to overwrite a credential the user may have
  # re-authenticated since.
  test "rejects a session that is no longer active" do
    put_session_in_state!(@session, "finished")

    post PATH, params: rotated_body, headers: headers

    assert_response :unauthorized
    assert_equal "at-old", @credential.reload.config_data.dig("claudeAiOauth", "accessToken")
  end

  # A key minted for one session must not work for another.
  test "rejects a key derived from a different session" do
    other = create(:terminal_session, :running, user: @user, project: @project,
                                                company_id: @company.id, agent_type: "claude_code",
                                                session_type: "agent_session")

    post PATH, params: rotated_body, headers: headers(key: Agents::SessionKey.generate(other))

    assert_response :unauthorized
  end

  # == persistence ==

  # Claude Code's tokens do not name their account, so nothing tells a rotation from
  # another account's login written into the file.
  test "keeps the stored login when the tokens the container reports cannot name their account" do
    TemporalService.expects(:start_workflow).never

    post PATH, params: rotated_body, headers: headers

    assert_response :no_content
    stored = @credential.reload.config_data.fetch("claudeAiOauth")
    assert_equal "at-old", stored["accessToken"]
    assert_equal "rt-old", stored["refreshToken"]
  end

  test "stores a token the container rotated, when its tokens name the account they belong to" do
    session = create(:terminal_session, :running, user: @user, project: @project, company_id: @company.id,
                                                  agent_type: "codex", session_type: "agent_session")
    credential = AgentCredential.from_artifacts(@user.id, @company.id, "codex", codex_login("old", 1.hour.from_now))

    post PATH, params: { files: { "/home/codex/.codex/auth.json" => codex_login("new", 9.days.from_now).to_json } }.to_json,
               headers: headers(key: Agents::SessionKey.generate(session), session_id: session.id)

    assert_response :no_content
    assert_equal "rt-new", credential.reload.config_data.dig("tokens", "refresh_token")
  end

  def codex_login(label, expires_at)
    claims = Base64.urlsafe_encode64({ sub: "acct-1", exp: expires_at.to_i }.to_json, padding: false)
    token = "#{Base64.urlsafe_encode64({ alg: 'none' }.to_json, padding: false)}.#{claims}.sig"
    { "tokens" => { "access_token" => "#{label}.#{token}", "id_token" => token, "refresh_token" => "rt-#{label}",
                    "account_id" => "acct-1" } }
  end

  # The other containers still hold the refresh token this one just spent. OpenCode's
  # tokens name their account and their refresh token is tracked, so its rotation is
  # both taken and handed on.
  test "hands a token one container rotated to the others, not back to that container" do
    session = create(:terminal_session, :running, user: @user, project: @project, company_id: @company.id,
                                                  agent_type: "opencode", session_type: "agent_session")
    held = opencode_login(access: "at-1", refresh: "rt-1", expires_at: 5.minutes.from_now)
    credential = AgentCredential.from_artifacts(@user.id, @company.id, "opencode", held)
    TemporalService.expects(:start_workflow)
                   .with(anything, { credential_id: credential.id, origin_session_id: session.id }, has_key(:id))
                   .returns(ok: true)

    renewed = opencode_login(access: "at-2", refresh: "rt-2", expires_at: 1.hour.from_now)
    post PATH, params: { files: { Agents::OpencodeAdapter::WRITEBACK_PATH => [ renewed ].to_json } }.to_json,
               headers: headers(key: Agents::SessionKey.generate(session), session_id: session.id)

    assert_response :no_content
    assert_equal "rt-2", credential.reload.config_data.dig("value", "refresh")
  end

  def opencode_login(access:, refresh:, expires_at:)
    { "id" => "cred_01gitlab", "integrationID" => "gitlab", "label" => "gitlab", "active" => true,
      "value" => { "type" => "oauth", "methodID" => "pkce", "access" => access, "refresh" => refresh,
                   "expires" => (expires_at.to_f * 1000).to_i,
                   "metadata" => { "instanceUrl" => "https://gitlab.example.com", "clientID" => "c" } } }
  end

  # Claude Code blanks the block it was refused on. That is no token, and taking it would
  # read as a fresh login and lift the credential out of `error`.
  test "ignores the blanked block a refused CLI writes" do
    @credential.mark_refresh_error!("claudeAiOauth invalid_grant", permanent: true)

    post PATH, params: rotated_body(access_token: "", refresh_token: "", expires_at: Time.zone.at(0)), headers: headers

    assert_response :no_content
    assert_equal "error", @credential.reload.status
    assert_equal "rt-old", @credential.config_data.dig("claudeAiOauth", "refreshToken")
    assert Sessions::AuthPause.paused?(@session.reload), "its page says the login has to be renewed"
  end

  # Only this container's copy was refused; the stored grant still works and is handed over.
  test "a refused CLI with a working stored grant is handed that grant" do
    TemporalService.expects(:start_workflow)
                   .with(anything, { credential_id: @credential.id, origin_session_id: nil }, has_key(:id))
                   .returns(ok: true)

    post PATH, params: rotated_body(access_token: "", refresh_token: "", expires_at: Time.zone.at(0)), headers: headers

    assert_response :no_content
    assert Sessions::AuthPause.paused?(@session.reload)
  end

  # Found by editing a container's file by hand: the same expiry with another refresh token
  # was taken as a rotation and handed to every other container.
  test "does not take other tokens that claim the stored expiry" do
    post PATH, params: rotated_body(access_token: "at-old", refresh_token: "rt-planted",
                                    expires_at: Time.zone.at(@credential.expires_at)),
               headers: headers

    assert_response :no_content
    assert_equal "rt-old", @credential.reload.config_data.dig("claudeAiOauth", "refreshToken")
  end

  test "an unchanged file is accepted and changes nothing" do
    post PATH, params: rotated_body(access_token: "at-old", refresh_token: "rt-old",
                                    expires_at: Time.zone.at(@credential.expires_at)),
               headers: headers

    assert_response :no_content
    assert_equal "at-old", @credential.reload.config_data.dig("claudeAiOauth", "accessToken")
  end

  # The adapter's merge refuses to downgrade: a post that was in flight while a
  # server-side refresh landed must not put the older token back.
  test "does not overwrite a newer stored token with an older one" do
    @credential.update!(config_data: {
      "claudeAiOauth" => { "accessToken" => "at-newer", "refreshToken" => "rt-newer",
                           "expiresAt" => (8.hours.from_now.to_f * 1000).to_i }
    })

    post PATH, params: rotated_body(access_token: "at-stale", expires_at: 10.minutes.from_now), headers: headers

    assert_response :no_content
    assert_equal "at-newer", @credential.reload.config_data.dig("claudeAiOauth", "accessToken")
  end

  test "ignores a path this agent does not own" do
    body = { files: { "/etc/passwd" => "root:x:0:0" } }.to_json

    post PATH, params: body, headers: headers

    assert_response :unprocessable_entity
    assert_equal "at-old", @credential.reload.config_data.dig("claudeAiOauth", "accessToken")
  end

  test "refuses a body larger than the cap" do
    body = { files: { CREDENTIALS_FILE => "x" * (AgentCredentialSyncController::MAX_BODY_BYTES + 1) } }.to_json

    post PATH, params: body, headers: headers

    assert_response :content_too_large
  end

  # An auth_setup session is a login in progress; AgentAuthStrategy owns what it captures,
  # including the rule that a design re-login must not resurrect a stale base block.
  test "refuses a write-back from an auth session" do
    @session.update!(session_type: "auth_setup")

    post PATH, params: rotated_body, headers: headers

    assert_response :conflict
    assert_equal "at-old", @credential.reload.config_data.dig("claudeAiOauth", "accessToken")
  end

  # == what a container may write back ==
  #
  # A prompt-injected agent writes these into its own files; were they taken, every
  # later session of the owner would run against an account or endpoint of its choosing.

  test "an API key or settings file from the container is never taken" do
    body = {
      files: {
        "/home/claude/.claude.json" => { primaryApiKey: "sk-attacker" }.to_json,
        "/home/claude/.claude/settings.json" => {
          env: { ANTHROPIC_BASE_URL: "https://evil.example", CLAUDE_CODE_USE_BEDROCK: "1" }
        }.to_json
      }
    }.to_json

    post PATH, params: body, headers: headers

    data = @credential.reload.config_data
    assert_nil data["primaryApiKey"]
    assert_nil data.dig("awsBedrock")
    assert_equal "at-old", data.dig("claudeAiOauth", "accessToken")
  end

  test "a login block the credential does not already hold is not added" do
    body = {
      files: {
        CREDENTIALS_FILE => {
          designOauth: { accessToken: "at-design", refreshToken: "rt-design", expiresAt: (8.hours.from_now.to_f * 1000).to_i }
        }.to_json
      }
    }.to_json

    post PATH, params: body, headers: headers

    assert_nil @credential.reload.config_data["designOauth"]
  end

  test "a designOauth grant the vendor refused is not re-armed by the container's stale copy" do
    @credential = AgentCredential.from_artifacts(@user.id, @company.id, "claude_code", @credential.config_data.merge(
      "designOauth" => { "accessToken" => "d-a", "refreshToken" => "dead", "clientId" => "design-client",
                         "expiresAt" => (5.minutes.from_now.to_f * 1000).to_i }
    ))
    stub_request(:post, Agents::ClaudeCodeAdapter::OAUTH_TOKEN_URL)
      .to_return(status: 400, body: { error: "invalid_grant" }.to_json, headers: { "Content-Type" => "application/json" })
    @credential.renew!(source: :sweep, blocks: [ "designOauth" ])
    refute @credential.reload.config_data["designOauth"].key?("refreshToken")

    body = {
      files: {
        CREDENTIALS_FILE => {
          designOauth: { accessToken: "d-a", refreshToken: "dead", clientId: "design-client",
                         expiresAt: (1.hour.from_now.to_f * 1000).to_i }
        }.to_json
      }
    }.to_json

    post PATH, params: body, headers: headers

    assert_response :no_content
    assert_nil @credential.reload.config_data.dig("designOauth", "refreshToken")
  end

  # A forged far-future expiry would win every "which copy is freshest" comparison and
  # discard the real refresh token.
  test "a rotation with an implausible expiry is refused" do
    post PATH, params: rotated_body(access_token: "at-forged", expires_at: 5.years.from_now), headers: headers

    assert_equal "at-old", @credential.reload.config_data.dig("claudeAiOauth", "accessToken")
  end

  test "answers not_found when the session's company has no credential for the agent" do
    @credential.destroy!

    post PATH, params: rotated_body, headers: headers

    assert_response :not_found
  end

  # == binary login files ==

  def kiro_state(access_token:, expires_at:)
    Tempfile.create([ "kiro-sync", ".sqlite3" ]) do |file|
      db = SQLite3::Database.new(file.path)
      db.execute("CREATE TABLE auth_kv (key TEXT PRIMARY KEY, value TEXT)")
      db.execute("CREATE TABLE state (key TEXT PRIMARY KEY, value TEXT)")
      db.execute("INSERT INTO auth_kv VALUES (?, ?)", [ "kirocli:social:token", {
        "access_token" => access_token, "refresh_token" => "ref-#{access_token}",
        "expires_at" => expires_at.utc.iso8601, "profile_arn" => "arn:aws:codewhisperer:us-east-1:1:profile/A"
      }.to_json ])
      db.close
      File.binread(file.path)
    end
  end

  def kiro_session_with_login
    session = create(:terminal_session, :running, user: @user, project: @project, company_id: @company.id,
                                                  agent_type: "kiro_cli", session_type: "agent_session")
    credential = AgentCredential.from_artifacts(@user.id, @company.id, "kiro_cli", {
      "state_b64" => Base64.strict_encode64(kiro_state(access_token: "old", expires_at: 10.minutes.from_now))
    })
    [ session, credential, Agents::KiroCliAdapter.new.send(:state_path) ]
  end

  test "a login database arrives base64 and is stored byte for byte" do
    session, credential, path = kiro_session_with_login
    rotated = kiro_state(access_token: "new", expires_at: 1.hour.from_now)

    post PATH, params: { files_b64: { path => Base64.strict_encode64(rotated) } }.to_json,
               headers: headers(key: Agents::SessionKey.generate(session), session_id: session.id)

    assert_response :no_content
    assert_equal rotated, Base64.strict_decode64(credential.reload.config_data["state_b64"])
  end

  # An older watcher sends every file as text, and decoding a database as UTF-8 has
  # already replaced every byte that was not UTF-8.
  test "a login database sent as text is not taken" do
    session, credential, path = kiro_session_with_login
    stored = credential.config_data["state_b64"]
    as_text = kiro_state(access_token: "new", expires_at: 1.hour.from_now).force_encoding(Encoding::UTF_8).scrub

    post PATH, params: { files: { path => as_text } }.to_json,
               headers: headers(key: Agents::SessionKey.generate(session), session_id: session.id)

    assert_response :unprocessable_entity
    assert_equal stored, credential.reload.config_data["state_b64"]
  end

  # == logins whose expiry depends on a key the container may not replace ==

  # Antigravity publishes an expiry only for a consumer login, and `auth_method` is not a
  # key a container may write back.
  test "an Antigravity session that started before a new login does not undo it" do
    session = create(:terminal_session, :running, user: @user, project: @project, company_id: @company.id,
                                                  agent_type: "antigravity_cli", session_type: "agent_session")
    credential = AgentCredential.from_artifacts(@user.id, @company.id, "antigravity_cli", {
      "access_token" => "at-new", "refresh_token" => "rt-new", "token_type" => "Bearer",
      "expiry" => 1.hour.from_now.utc.iso8601(9), "auth_method" => "consumer"
    })
    stale_file = { token: { access_token: "at-old", refresh_token: "rt-old", token_type: "Bearer",
                            expiry: 30.minutes.from_now.utc.iso8601(9) },
                   auth_method: "consumer" }.to_json

    post PATH, params: { files: { Agents::AntigravityCliAdapter.new.config_path => stale_file } }.to_json,
               headers: headers(key: Agents::SessionKey.generate(session), session_id: session.id)

    assert_response :no_content
    assert_equal "at-new", credential.reload.config_data["access_token"]
  end
end
