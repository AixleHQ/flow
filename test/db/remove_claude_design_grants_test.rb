# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261223141511_remove_claude_design_grants")

class RemoveClaudeDesignGrantsTest < ActiveSupport::TestCase
  def migrate
    migration = RemoveClaudeDesignGrants.new
    migration.suppress_messages { migration.up }
  end

  def login = { "accessToken" => "a", "refreshToken" => "r", "expiresAt" => (6.hours.from_now.to_f * 1000).to_i }

  def design = { "accessToken" => "d", "refreshToken" => "d-r", "expiresAt" => (5.minutes.from_now.to_f * 1000).to_i }

  def credential_with(config)
    user = create(:user)
    AgentCredential.from_artifacts(user.id, create(:company_membership, user: user).company_id, "claude_code", config)
  end

  test "only the Design grant goes, and the login's own expiry takes over" do
    base = login
    credential = credential_with({ "claudeAiOauth" => base, "designOauth" => design })
    credential.update_columns(metadata: credential.metadata.merge("default_model" => "opus"))

    migrate

    credential.reload
    assert_equal({ "claudeAiOauth" => base }, credential.config_data)
    assert_equal [ %w[claudeAiOauth], %w[claudeAiOauth], "opus" ],
                 credential.metadata.values_at("config_keys", "artifact_keys", "default_model")
    assert_in_delta base["expiresAt"] / 1000, credential.expires_at.to_i, 1
    assert_equal "active", credential.status
  end

  test "an API key login is left with no expiry, and an unreadable credential stops nothing" do
    unreadable = credential_with({ "designOauth" => design })
    unreadable.update_columns(encrypted_config_data: "not-a-ciphertext")
    api_key = credential_with({ "primaryApiKey" => "sk", "designOauth" => design })

    migrate

    assert_equal({ "primaryApiKey" => "sk" }, api_key.reload.config_data)
    assert_nil api_key.expires_at
    assert_equal "not-a-ciphertext", unreadable.reload.encrypted_config_data
  end
end
