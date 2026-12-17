# frozen_string_literal: true

require "test_helper"

module Sessions
  class ChatInputTest < ActiveSupport::TestCase
    setup do
      @runtime = stub_container_runtime
      user = create(:user, :with_company)
      project = create(:project, owner: user, company: user.companies.first)
      @session = create(:terminal_session, user: user, project: project, agent_type: "claude_code",
                                           state: "ready", container_id: "ctr-chat", interface: "chat")
      Rails.logger.stubs(:warn)
    end

    teardown do
      cleanup_runtime_overrides
    end

    def bridge_state(state) = @runtime.answer_exec(Chat::Bridge::DIR, stdout: { state: state }.to_json)

    def typed = @runtime.execs.select { |cmd| cmd.first == "tmux" }

    test "types the message while the bridge rests between turns" do
      bridge_state("ready")

      result = ChatInput.new(@session, runtime: @runtime).say("  Rename the helper.  ")

      assert result.ok?
      assert_equal [ [ "tmux", "send-keys", "-t", "agent", "-l", "--", "Rename the helper.", ";",
                       "run-shell", "sleep 0.2", ";", "send-keys", "-t", "agent", "Enter" ] ], typed
    end

    test "a message of several lines is pasted whole, without the controls a terminal would act on" do
      bridge_state("ready")

      assert ChatInput.new(@session, runtime: @runtime).say("First line\r\n\e[201~second line\u0007").ok?

      assert_equal [ [ "tmux", "set-buffer", "-b", "aixle-input", "--", "First line\n[201~second line", ";",
                       "paste-buffer", "-p", "-d", "-b", "aixle-input", "-t", "agent", ";",
                       "run-shell", "sleep 1", ";", "send-keys", "-t", "agent", "Enter" ] ], typed
    end

    test "refuses while the agent starts, works or has stopped" do
      %w[starting working exited].zip(%i[busy busy closed]).each do |state, status|
        bridge_state(state)

        assert_equal status, ChatInput.new(@session, runtime: @runtime).say("hello").status
      end
      assert_empty typed
    end

    # The test's own connection is pinned and shared, and takes its own lock again: the
    # first message's lock is held from a connection of its own, as another process's is.
    test "a second message while the first is on its way is turned away" do
      config = TerminalSession.connection_db_config.configuration_hash
      other = PG.connect({ host: config[:host], port: config[:port], dbname: config[:database],
                           user: config[:username], password: config[:password] }.compact)
      other.exec_params("SELECT pg_advisory_lock(hashtextextended($1, 0))", [ "chat_input:#{@session.id}" ])

      result = ChatInput.new(@session, runtime: @runtime).say("hello")

      assert_equal :busy, result.status
      assert_match(/on its way/, result.error)
      assert_empty @runtime.execs
    ensure
      other&.close
    end

    test "refuses an empty or an overlong message without asking the bridge" do
      assert_equal :invalid, ChatInput.new(@session, runtime: @runtime).say(" \n ").status
      assert_equal :invalid, ChatInput.new(@session, runtime: @runtime).say("a" * (ChatInput::MAX_LENGTH + 1)).status
      assert_empty @runtime.execs
    end

    test "a session that has ended takes no message" do
      @session.update_columns(state: "finished")

      assert_equal :closed, ChatInput.new(@session, runtime: @runtime).say("hello").status
      assert_empty @runtime.execs
    end

    test "a session that runs its CLI's own terminal takes nothing from a chat" do
      @session.update_columns(interface: "terminal")

      assert_equal :closed, ChatInput.new(@session, runtime: @runtime).say("hello").status
      assert_equal :closed, ChatInput.new(@session, runtime: @runtime).stop.status
      assert_empty @runtime.execs
    end

    test "a bridge that cannot be read is a failure, not a go-ahead" do
      @runtime.answer_exec(Chat::Bridge::DIR, exit_code: 1)

      assert_equal :failed, ChatInput.new(@session, runtime: @runtime).say("hello").status
      assert_empty typed
    end

    test "stop presses Escape only while the bridge runs a turn" do
      bridge_state("ready")

      assert_equal :idle, ChatInput.new(@session, runtime: @runtime).stop.status

      bridge_state("working")

      assert_equal :stopped, ChatInput.new(@session, runtime: @runtime).stop.status
      assert_equal [ [ "tmux", "send-keys", "-t", "agent", "Escape" ] ], typed
    end
  end
end
