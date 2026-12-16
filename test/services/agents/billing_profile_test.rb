# frozen_string_literal: true

require "test_helper"

# Agents::BaseAdapter#billing_profile per runtime: how a stored login's tokens are paid for,
# as Insights is told (docs/design/insights-otlp-relay.md §4). Claude Code's and Kiro's cases
# are in Insights::MetadataTest.
class Agents::BillingProfileTest < ActiveSupport::TestCase
  test "a Codex ChatGPT login is a subscription on the plan its id_token names" do
    id_token = jwt("https://api.openai.com/auth" => { "chatgpt_plan_type" => "pro", "chatgpt_account_id" => "acc-1" })

    assert_equal({ "billing_mode" => "subscription", "subscription_type" => "pro", "inference_provider" => "openai" },
                 profile("codex", "tokens" => { "access_token" => "at", "refresh_token" => "rt", "id_token" => id_token }))
    assert_equal({ "billing_mode" => "subscription", "inference_provider" => "openai" },
                 profile("codex", "tokens" => { "access_token" => "at" }))
  end

  test "a Codex API key is API usage billed by OpenAI" do
    assert_equal({ "billing_mode" => "api_usage", "inference_provider" => "openai" },
                 profile("codex", "OPENAI_API_KEY" => "sk-proj-secret"))
  end

  test "a Gemini API key is API usage billed by Google" do
    assert_equal({ "billing_mode" => "api_usage", "inference_provider" => "google" }, profile("gemini_cli", "api_key" => "AIza-secret"))
    assert_nil profile("gemini_cli", {})
  end

  test "a Grok API key is API usage, a signed-in Grok account a subscription" do
    api_key = { "auth" => { Agents::GrokAdapter::API_KEY_SCOPE => { "key" => "xai-secret" } }, "api_key" => "xai-secret" }
    oauth = { "auth" => { Agents::GrokAdapter::OAUTH_SCOPE => { "key" => "session-token" } } }

    assert_equal({ "billing_mode" => "api_usage", "inference_provider" => "xai" }, profile("grok", api_key))
    assert_equal({ "billing_mode" => "subscription", "inference_provider" => "xai" }, profile("grok", oauth))
  end

  test "Cursor, Copilot and Antigravity logins are subscriptions" do
    assert_equal({ "billing_mode" => "subscription" }, profile("cursor_cli", "accessToken" => "cursor-jwt"))
    assert_equal({ "billing_mode" => "subscription" }, profile("copilot_cli", "token" => "gho_secret", "login" => "octocat"))
    assert_equal({ "billing_mode" => "subscription" }, profile("antigravity_cli", "access_token" => "ya29.secret", "auth_method" => "oauth"))
  end

  test "a login with nothing to read, or a runtime that fronts many providers, says nothing" do
    %w[codex grok cursor_cli copilot_cli antigravity_cli kiro_cli claude_code].each do |agent_type|
      assert_nil profile(agent_type, {}), agent_type
    end
    assert_nil profile("opencode", "integrationID" => "anthropic", "value" => { "type" => "key", "key" => "sk-ant-api03-secret" })
  end

  private

  def profile(agent_type, credentials)
    AgentCredentialsService.for(agent_type).adapter.billing_profile(credentials)
  end

  def jwt(claims)
    [ { alg: "none" }, claims ].map { |part| Base64.urlsafe_encode64(part.to_json, padding: false) }.join(".") + ".sig"
  end
end
