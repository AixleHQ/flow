# frozen_string_literal: true

require "test_helper"

class Sessions::TerminalPresenceTest < ActiveSupport::TestCase
  setup do
    freeze_time
    @runtime = stub_container_runtime
    @session = create(:terminal_session, user: create(:user), session_type: "agent_session", mode: "interactive", container_id: "c-1", state: "ready")
  end

  def presence = Sessions::TerminalPresence.read([ @session ])[@session.id]

  test "says when the person was last active, by the container's own clock" do
    @runtime.set_terminal_clients([ [ false, 45.minutes.ago ], [ false, 40.minutes.ago ] ], now: Time.current)

    assert_equal({ open: true, active_at: 40.minutes.ago }, presence)
  end

  test "someone watching read-only is not the session's person" do
    @runtime.set_terminal_clients([ [ true, 1.minute.ago ] ])

    assert_equal({ open: false, active_at: nil }, presence)
  end

  test "a container that does not answer, and a chat session, say nothing" do
    @runtime.unreachable_on_exec("list-clients")
    assert_nil presence

    @session.interface = "chat"
    assert_nil presence
  end
end
