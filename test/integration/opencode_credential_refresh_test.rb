# frozen_string_literal: true

require "test_helper"

# The refresh broker (Agents::RefreshBroker) for an opencode login: opencode renews a due
# credential whenever one of its processes starts, so a container presents a refresh token
# Flow may already have rotated, at an endpoint that depends on the login.
class OpencodeCredentialRefreshTest < ActionDispatch::IntegrationTest
  PATH = "/agents/credentials/refresh"

  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @session = create(:terminal_session, :running, user: @user, project: @project,
                                                   company_id: @company.id, agent_type: "opencode",
                                                   session_type: "workflow_step")
  end

  def login(integration, method_id, access:, refresh:, metadata: nil)
    { "id" => "cred_01#{integration}", "integrationID" => integration, "label" => integration, "active" => true,
      "value" => { "type" => "oauth", "methodID" => method_id, "access" => access, "refresh" => refresh,
                   "expires" => (1.hour.from_now.to_f * 1000).to_i, "metadata" => metadata }.compact }
  end

  def sign_in(entry)
    AgentCredential.from_artifacts(@user.id, @company.id, "opencode", entry)
  end

  def headers
    { "X-Session-Id" => @session.id.to_s, "X-Agent-Key" => Agents::SessionKey.generate(@session),
      "CONTENT_TYPE" => "application/json" }
  end

  def form_refresh(url, refresh_token, **params)
    { url: url, content_type: "application/x-www-form-urlencoded",
      token_request: URI.encode_www_form(grant_type: "refresh_token", refresh_token: refresh_token, **params) }.to_json
  end

  test "answers a ChatGPT token Flow already rotated with the current pair, in the shape opencode reads" do
    sign_in(login("openai", "chatgpt-browser", access: "at-1", refresh: "rt-1"))
    sign_in(login("openai", "chatgpt-browser", access: "at-2", refresh: "rt-2"))

    post PATH, params: form_refresh(Agents::OpencodeAdapter::OPENAI_CODEX_TOKEN_URL, "rt-1",
                                    client_id: Agents::OpencodeAdapter::OPENAI_CODEX_CLIENT_ID), headers: headers

    assert_response :ok
    answer = JSON.parse(response.parsed_body["body"])
    assert_equal %w[at-2 rt-2 at-2], answer.values_at("access_token", "refresh_token", "id_token")
    assert_in_delta 3600, answer["expires_in"], 5
    assert_not_requested :post, Agents::OpencodeAdapter::OPENAI_CODEX_TOKEN_URL
  end

  test "brokers a Snowflake login at its own account and nowhere else" do
    sign_in(login("snowflake-cortex", "browser", access: "at-1", refresh: "rt-1", metadata: { "account" => "ORG-ACCT1" }))
    sign_in(login("snowflake-cortex", "browser", access: "at-2", refresh: "rt-2", metadata: { "account" => "ORG-ACCT1" }))

    post PATH, params: form_refresh("https://org-acct1.snowflakecomputing.com/oauth/token-request", "rt-1"), headers: headers

    assert_response :ok
    assert_equal "at-2", JSON.parse(response.parsed_body["body"])["access_token"]

    post PATH, params: form_refresh("https://other-acct.snowflakecomputing.com/oauth/token-request", "rt-1"), headers: headers

    assert_response :no_content
  end
end
