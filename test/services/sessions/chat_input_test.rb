# frozen_string_literal: true

require "test_helper"

module Sessions
  class ChatInputTest < ActiveSupport::TestCase
    setup do
      @runtime = stub_container_runtime
      user = create(:user, :with_company)
      project = create(:project, owner: user, company: user.companies.first)
      @session = create(:terminal_session, user: user, project: project, agent_type: "claude_code",
                                           state: "ready", container_id: "ctr-chat")
      Rails.logger.stubs(:warn)
    end

    teardown do
      cleanup_runtime_overrides
    end

    def pane(name) = file_fixture("terminal_panes/claude_code/#{name}.ansi").read

    def screens(first, second = first, pastes: true)
      out = [ first, second, pastes ? "1" : "0" ].join("\n#{ChatInput::SCREEN_BREAK}\n")
      @runtime.answer_exec(ChatInput::SCREEN_BREAK, stdout: "#{out}\n")
    end

    def typed = @runtime.execs.select { |cmd| cmd.first == "tmux" }

    test "types the message while the agent rests at an empty prompt" do
      screens(pane("turn_ended_80x24"))

      result = ChatInput.new(@session, runtime: @runtime).say("  Rename the helper.  ")

      assert result.ok?
      assert_equal [ [ "tmux", "send-keys", "-t", "agent", "-l", "--", "Rename the helper.", ";",
                       "run-shell", "sleep 0.2", ";", "send-keys", "-t", "agent", "Enter" ] ], typed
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

    # Typed during a turn, Codex and Kiro take a message as steering and drop the turn's work.
    test "refuses while the screen moves, as it does through a turn" do
      screens(pane("working_80x24"), pane("turn_ended_80x24"))

      result = ChatInput.new(@session, runtime: @runtime).say("hello")

      assert_equal :busy, result.status
      assert_match(/still working/, result.error)
      assert_empty typed
    end

    test "Kiro takes a message while it connects its servers, which it queues, and not while it launches" do
      @session.update!(agent_type: "kiro_cli")
      kiro = ->(name) { file_fixture("terminal_panes/kiro_cli/#{name}.txt").read }

      screens(kiro.call("launching"))
      starting = ChatInput.new(@session, runtime: @runtime).say("hello")

      assert_equal :busy, starting.status
      assert_match(/still starting/, starting.error)
      assert_empty typed

      screens(kiro.call("initializing_80x24"), kiro.call("initializing_redrawn_80x24"))

      assert_predicate ChatInput.new(@session, runtime: @runtime).say("hello"), :ok?
      assert_equal 1, typed.size
    end

    test "a CLI's own command sent from the chat is kept for the chat to show, a message is not" do
      screens(pane("turn_ended_80x24"))

      ChatInput.new(@session, runtime: @runtime).say("/compact keep the plan")
      ChatInput.new(@session, runtime: @runtime).say("/workspace/app is empty, why?")
      ChatInput.new(@session, runtime: @runtime).say("Rename the helper.")

      assert_equal [ "/compact keep the plan" ], @session.reload.chat_commands.pluck("text")
      assert_predicate Time.zone.parse(@session.chat_commands.first["at"]), :present?
    end

    test "refuses while something the person left in the terminal holds the prompt" do
      screens(pane("drafted_80x24"))

      result = ChatInput.new(@session, runtime: @runtime).say("hello")

      assert_equal :busy, result.status
      assert_match(/terminal is waiting/, result.error)
      assert_empty typed
    end

    test "a message of several lines is pasted whole, without the controls a terminal would act on" do
      screens(pane("turn_ended_80x24"))

      assert ChatInput.new(@session, runtime: @runtime).say("First line\r\n\e[201~second line\u0007").ok?

      assert_equal [ [ "tmux", "set-buffer", "-b", "aixle-input", "--", "First line\n[201~second line", ";",
                       "paste-buffer", "-p", "-d", "-b", "aixle-input", "-t", "agent", ";",
                       "run-shell", "sleep 1", ";", "send-keys", "-t", "agent", "Enter" ] ], typed
    end

    # tmux brackets a paste only for a CLI that asked for it; unbracketed, each line would go alone.
    test "refuses a message of several lines when the CLI does not take a bracketed paste" do
      screens(pane("turn_ended_80x24"), pastes: false)

      result = ChatInput.new(@session, runtime: @runtime).say("First line\nsecond line")

      assert_equal :invalid, result.status
      assert_match(/one line/, result.error)
      assert_empty typed
    end

    test "refuses an empty or an overlong message without reading the pane" do
      assert_equal :invalid, ChatInput.new(@session, runtime: @runtime).say(" \n ").status
      assert_equal :invalid, ChatInput.new(@session, runtime: @runtime).say("a" * (ChatInput::MAX_LENGTH + 1)).status
      assert_empty @runtime.execs
    end

    test "a session that has ended takes no message" do
      @session.update_columns(state: "finished")

      assert_equal :closed, ChatInput.new(@session, runtime: @runtime).say("hello").status
      assert_empty @runtime.execs
    end

    test "a pane that cannot be read is a failure, not a go-ahead" do
      @runtime.answer_exec(ChatInput::SCREEN_BREAK, exit_code: 1)

      assert_equal :failed, ChatInput.new(@session, runtime: @runtime).say("hello").status
      assert_empty typed
    end

    test "stop presses the CLI's interrupt key during a turn" do
      screens(pane("working_80x24"), pane("turn_ended_80x24"))

      assert_equal :stopped, ChatInput.new(@session, runtime: @runtime).stop.status
      assert_equal [ [ "tmux", "send-keys", "-t", "agent", "Escape" ] ], typed
    end

    # Copilot and Cursor stop on Ctrl-C, which at their prompt starts quitting instead.
    test "stop presses nothing while the agent rests" do
      screens(pane("turn_ended_80x24"))

      assert_equal :idle, ChatInput.new(@session, runtime: @runtime).stop.status
      assert_empty typed
    end

    test "stop is refused for a CLI whose interrupt key was not measured" do
      AgentCredentialsService.stubs(:for).with("claude_code").returns(stub(adapter: stub(interrupt_keys: nil)))

      assert_equal :unsupported, ChatInput.new(@session, runtime: @runtime).stop.status
      assert_empty @runtime.execs
    end

    def bridge_state(state) = @runtime.answer_exec(Chat::Bridge::DIR, stdout: { state: state }.to_json)

    test "a chat-interface session's bridge says when it takes a message, and takes several lines as one" do
      @session.update!(interface: "chat")
      bridge_state("ready")

      assert_predicate ChatInput.new(@session, runtime: @runtime).say("/compact\nkeep the plan"), :ok?
      assert_equal [ "tmux", "set-buffer" ], typed.sole.first(2)
      assert_empty @session.reload.chat_commands

      %w[starting working exited].zip(%i[busy busy closed]).each do |state, status|
        bridge_state(state)

        assert_equal status, ChatInput.new(@session, runtime: @runtime).say("hello").status
      end
      assert_equal 1, typed.size
    end

    test "stop presses Escape in a chat-interface session only while its bridge runs a turn" do
      @session.update!(interface: "chat", agent_type: "copilot_cli")
      bridge_state("ready")

      assert_equal :idle, ChatInput.new(@session, runtime: @runtime).stop.status

      bridge_state("working")

      assert_equal :stopped, ChatInput.new(@session, runtime: @runtime).stop.status
      assert_equal [ [ "tmux", "send-keys", "-t", "agent", "Escape" ] ], typed
    end
  end
end
