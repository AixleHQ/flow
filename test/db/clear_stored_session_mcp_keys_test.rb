# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261218131955_clear_stored_session_mcp_keys")

class ClearStoredSessionMCPKeysTest < ActiveSupport::TestCase
  test "every stored key is cleared, live sessions included, and each session still has its key" do
    user = create(:user, :with_company)
    project = create(:project, company: user.companies.first, owner: user)
    live = create(:terminal_session, :agent_session, :started, user: user, project: project)
    ended = create(:terminal_session, :agent_session, user: user, project: project)
    ended.update_column(:state, "finished")
    connection = TerminalSession.connection
    connection.execute("UPDATE terminal_sessions SET mcp_key = 'stored-' || id WHERE id IN (#{live.id}, #{ended.id})")

    ClearStoredSessionMCPKeys.new.tap { |m| m.suppress_messages { m.up } }

    assert_equal 0, connection.select_value("SELECT count(*) FROM terminal_sessions WHERE mcp_key IS NOT NULL")
    assert_equal live, MCP::SessionKey.lookup(live.reload.mcp_key)
  end
end
