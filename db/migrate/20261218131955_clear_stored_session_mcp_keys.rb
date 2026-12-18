# frozen_string_literal: true

# A session's MCP key is derived (MCP::SessionKey), and the stored copy of a live
# session's key was that same value in plaintext. Nothing reads the column any
# more. Pods of the previous release still fill it for the sessions they create
# while this release rolls out; the migration that drops the column takes those.
class ClearStoredSessionMCPKeys < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  BATCH = 10_000

  def up
    loop do
      cleared = exec_update(<<~SQL.squish)
        UPDATE terminal_sessions SET mcp_key = NULL
        WHERE id IN (SELECT id FROM terminal_sessions WHERE mcp_key IS NOT NULL LIMIT #{BATCH})
      SQL
      break if cleared.zero?
    end
  end

  def down; end
end
