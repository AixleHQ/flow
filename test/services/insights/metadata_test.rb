# frozen_string_literal: true

require "test_helper"

# Insights::Metadata (docs/design/insights-otlp-relay.md §4): the resource attributes Flow
# sets on every batch it relays, the person and how their agent's tokens are paid for among
# them. The billing attributes come from the credential the session launched on, through its
# adapter (Agents::BaseAdapter#billing_profile).
class Insights::MetadataTest < ActiveSupport::TestCase
  BILLING_KEYS = %w[aixle_flow.agent.billing_mode aixle_flow.agent.subscription_type aixle_flow.agent.inference_provider].freeze

  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company, email: "dana.reyes@example.test")
    @project = create(:project, company: @company, owner: @user)
    @session = create(:terminal_session, :running, user: @user, project: @project, agent_type: "claude_code")
  end

  test "a session carries its person's email, whoever Insights knows" do
    assert_equal "dana.reyes@example.test", attributes["user.email"]
  end

  test "a session on a Claude subscription login says so, with its plan" do
    launch_on("claude_code", "claudeAiOauth" => { "accessToken" => "sk-ant-oat01-secret", "refreshToken" => "sk-ant-ort01-secret",
                                                  "subscriptionType" => "max" })

    assert_equal({ "aixle_flow.agent.billing_mode" => "subscription", "aixle_flow.agent.subscription_type" => "max",
                   "aixle_flow.agent.inference_provider" => "anthropic" }, billing_attributes)
  end

  test "a Claude subscription login without its plan in the token block takes it from the account profile" do
    launch_on("claude_code", "claudeAiOauth" => { "accessToken" => "sk-ant-oat01-secret" },
                             "oauthAccount" => { "organizationType" => "claude_team" })

    assert_equal "team", billing_attributes["aixle_flow.agent.subscription_type"]
  end

  test "a session on an API key or a Platform sign-in is API usage billed by Anthropic, with no plan" do
    [ { "primaryApiKey" => "sk-ant-api03-secret" },
      { "platformOauth" => { "accessToken" => "sk-ant-oat01-platform" } } ].each do |config|
      launch_on("claude_code", config)

      assert_equal({ "aixle_flow.agent.billing_mode" => "api_usage", "aixle_flow.agent.inference_provider" => "anthropic" },
                   billing_attributes, config.keys.first)
    end
  end

  test "a session on Bedrock is API usage billed by AWS, with no plan" do
    launch_on("claude_code", "awsBedrock" => { "region" => "us-east-1", "auth" => "aws_oidc" },
                             "claudeAiOauth" => { "accessToken" => "sk-ant-oat01-left-over", "subscriptionType" => "max" })

    assert_equal({ "aixle_flow.agent.billing_mode" => "api_usage", "aixle_flow.agent.inference_provider" => "aws_bedrock" },
                 billing_attributes)
  end

  test "a Kiro session is a subscription" do
    @session.update!(agent_type: "kiro_cli")
    launch_on("kiro_cli", "state_b64" => Base64.strict_encode64("SQLite format 3\u0000"))

    assert_equal({ "aixle_flow.agent.billing_mode" => "subscription" }, billing_attributes)
  end

  test "a session with no credential, or a login that does not say how it is paid, sends none of them" do
    assert_empty billing_attributes

    launch_on("claude_code", "theme" => "dark")
    assert_empty billing_attributes
  end

  test "a plan is never sent beside API usage" do
    @session.record_agent_billing!("billing_mode" => "api_usage", "subscription_type" => "max", "inference_provider" => "anthropic")

    assert_not billing_attributes.key?("aixle_flow.agent.subscription_type")
  end

  test "the session keeps what it launched on when its person signs in another way later" do
    credential = create(:agent_credential, user: @user, company: @company, agent_type: "claude_code",
                                           config_data: { "claudeAiOauth" => { "accessToken" => "sk-ant-oat01-secret", "subscriptionType" => "pro" } })
    launch_on("claude_code", credential.config_data)
    credential.update!(config_data: { "primaryApiKey" => "sk-ant-api03-secret" })

    assert_equal "subscription", attributes(@session.reload)["aixle_flow.agent.billing_mode"]
  end

  test "no credential data reaches the attributes" do
    launch_on("claude_code", "claudeAiOauth" => { "accessToken" => "sk-ant-oat01-secret", "refreshToken" => "sk-ant-ort01-secret",
                                                  "subscriptionType" => "max" },
                             "oauthAccount" => { "accountUuid" => "acc-1234", "organizationUuid" => "org-5678",
                                                 "organizationType" => "claude_max" })

    values = Insights::Metadata.new(@session).attributes.map { |kv| kv.dig("value", "stringValue") }
    assert values.all?(String)
    assert_empty values.grep(/sk-ant|acc-1234|org-5678/)
  end

  private

  def launch_on(agent_type, config)
    @session.record_agent_billing!(AgentCredentialsService.for(agent_type).adapter.billing_profile(config))
  end

  def attributes(session = @session)
    Insights::Metadata.new(session).attributes.to_h { |kv| [ kv["key"], kv.dig("value", "stringValue") ] }
  end

  def billing_attributes
    attributes.slice(*BILLING_KEYS)
  end
end
