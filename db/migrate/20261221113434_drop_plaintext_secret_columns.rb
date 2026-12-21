# frozen_string_literal: true

# The release before this one stopped reading these columns as the source of a
# secret, so it has to be fully rolled out before this runs: an older release
# still authenticates by them.
#
# Plaintext that a pod of that older release wrote during its rollout is newer
# than the encrypted copy, so it is encrypted here before the column goes. A
# stored session key needs no rescue: the key is derived (MCP::SessionKey).
#
# Dropped without an `ignored_columns` release first, by choice, for
# `repositories` and `mcp_servers`: a pod still on the previous release knows
# the columns and names them in every INSERT, so adding a repository or an MCP
# server fails on such a pod between DB Migrate and the end of the rollout.
class DropPlaintextSecretColumns < ActiveRecord::Migration[8.1]
  MCP_SECRET_FIELDS = %w[headers env].freeze

  def up
    encrypt_remaining_webhook_secrets
    encrypt_remaining_mcp_secrets

    remove_index :repositories, name: "index_repositories_on_webhook_secret", if_exists: true
    remove_column :repositories, :webhook_secret
    remove_column :mcp_servers, :headers
    remove_column :mcp_servers, :env
    remove_index :terminal_sessions, name: "index_terminal_sessions_on_mcp_key", if_exists: true
    remove_column :terminal_sessions, :mcp_key

    [ Repository, MCPServer, TerminalSession ].each(&:reset_column_information)
  end

  def down
    add_column :terminal_sessions, :mcp_key, :string
    add_index :terminal_sessions, :mcp_key, unique: true
    add_column :mcp_servers, :env, :jsonb, default: {}
    add_column :mcp_servers, :headers, :jsonb, default: {}
    add_column :repositories, :webhook_secret, :string
    add_index :repositories, :webhook_secret, unique: true

    [ Repository, MCPServer, TerminalSession ].each(&:reset_column_information)
  end

  private

  def encrypt_remaining_webhook_secrets
    Repository.reset_column_information
    encrypted = 0
    Repository.unscoped.where.not(webhook_secret: [ nil, "" ]).find_each do |repository|
      cipher = repository.send(:encrypt_secret, repository.read_attribute(:webhook_secret), column: "encrypted_webhook_secret")
      repository.update_columns(encrypted_webhook_secret: cipher)
      encrypted += 1
    end
    say "encrypted the plaintext webhook secret of #{encrypted} repositories"
  end

  def encrypt_remaining_mcp_secrets
    MCPServer.reset_column_information
    encrypted = 0
    MCPServer.unscoped.find_each do |server|
      changes = MCP_SECRET_FIELDS.each_with_object({}) do |field, memo|
        plaintext = server.read_attribute(field)
        next if plaintext.blank?

        map = plaintext.to_h.each_with_object({}) { |(key, item), values| values[key.to_s] = item.to_s unless item.nil? }
        memo[:"encrypted_#{field}"] = server.send(:encrypt_secret, map.to_json, column: "encrypted_#{field}") if map.any?
      end
      next if changes.empty?

      server.update_columns(changes)
      encrypted += 1
    end
    say "encrypted the plaintext header and env values of #{encrypted} MCP servers"
  end
end
