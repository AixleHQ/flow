# frozen_string_literal: true

# Standalone Claude Design has closed, and with it the OAuth client its grants were issued
# to. The grant sat beside the Claude Code login in the same encrypted blob; only it goes.
class RemoveClaudeDesignGrants < ActiveRecord::Migration[8.1]
  KEY = "designOauth"

  def up
    removed = 0
    unreadable = 0
    rows = AgentCredential.where(agent_type: "claude_code")
                          .where("metadata->'config_keys' ? :key OR metadata->'artifact_keys' ? :key", key: KEY)
    rows.find_each do |credential|
      credential.with_lock { remove_grant(credential) }
      removed += 1
    rescue Encryptable::DecryptionError
      unreadable += 1
    end
    say "removed #{removed} grants, #{unreadable} credentials could not be read"
  end

  def down
    # Nothing to restore: the grants no longer work.
  end

  private

  def remove_grant(credential)
    credential.config_data = credential.config_data.except(KEY)
    metadata = credential.metadata
    metadata = metadata.merge("artifact_keys" => metadata["artifact_keys"] - [ KEY ]) if metadata["artifact_keys"]
    expiry = credential.adapter.token_expires_at(credential.config_data)
    credential.update_columns(encrypted_config_data: credential.encrypted_config_data, metadata: metadata,
                              expires_at: expiry && Time.zone.at(expiry / 1000.0))
  end
end
