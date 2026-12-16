# frozen_string_literal: true

require "test_helper"
require "open3"
require "pty"

module Sessions
  module Chat
    class BridgeTest < ActiveSupport::TestCase
      setup do
        @user = create(:user, :with_company)
        @project = create(:project, owner: @user, company: @user.companies.first)
      end

      def build_session(**attributes)
        build(:terminal_session, user: @user, project: @project, session_type: "agent_session", **attributes)
      end

      def adapter(agent_type) = AgentCredentialsService.for(agent_type).adapter

      test "a work session reads as its person reads sessions" do
        @user.update!(session_view: "chat")

        assert_equal "chat", Bridge.interface_for(build_session)
        assert_equal "terminal", Bridge.interface_for(build_session(session_type: "auth_setup"))

        @user.update!(session_view: "terminal")

        assert_equal "terminal", Bridge.interface_for(build_session)
      end

      test "a session asked to run as a chat or in the terminal does, whatever its person's profile says" do
        @user.update!(session_view: "terminal")

        assert_equal "chat", Bridge.interface_for(build_session, requested: "chat")

        @user.update!(session_view: "chat")

        assert_equal "terminal", Bridge.interface_for(build_session, requested: "terminal")
        assert_equal "chat", Bridge.interface_for(build_session, requested: "bogus")
      end

      test "a session on a runner's own machine keeps the terminal, which is where its CLI runs" do
        @user.update!(session_view: "chat")
        runner = create(:runner, :coder, company: @project.company, config: { "execution_mode" => "host" })

        assert_equal "terminal", Bridge.interface_for(build_session(runner: runner))
        assert_equal "terminal", Bridge.interface_for(build_session(runner: runner), requested: "chat")
      end

      test "a restored session keeps the interface it was suspended with" do
        @user.update!(session_view: "terminal")
        origin = create(:terminal_session, user: @user, project: @project, session_type: "agent_session", interface: "chat")

        assert_equal "chat", Bridge.interface_for(build_session(restored_from_session: origin))
      end

      test "every runtime has a protocol the bridge speaks" do
        AgentCredentialsService.supported_agents.each do |agent_type|
          assert Bridge.supported?(agent_type), "#{agent_type} has no chat command"
        end
      end

      test "the launch command runs the bridge, and the CLI with its protocol after the separator" do
        command = Bridge.launch_command(adapter("kiro_cli"), mode: "interactive", model: "claude-haiku-4.5", effort: "high",
                                                             prompt_path: "/tmp/.aixle-prompt", resume_id: "sess 1")

        assert_equal "node #{Bridge::SCRIPT_PATH} --dialect acp --model claude-haiku-4.5 --effort high " \
                     "--prompt-file /tmp/.aixle-prompt --resume sess\\ 1 -- kiro-cli acp --agent-engine v3", command
        assert_match Regexp.new(Bridge::PROCESS), command
        assert_no_match Regexp.new(Bridge::PROCESS), "sh -c pkill -TERM -f #{Shellwords.shellescape(Bridge::PROCESS)}"
      end

      test "a model the CLI's command line takes goes there, and the bridge is not asked to set it" do
        claude = Bridge.launch_command(adapter("claude_code"), mode: "interactive", model: "haiku", effort: nil, resume_id: "abc")

        assert_equal "node #{Bridge::SCRIPT_PATH} --dialect claude --resume abc -- claude --model haiku -p --input-format stream-json " \
                     "--output-format stream-json --verbose --include-partial-messages --resume abc", claude
      end

      # The bridge shows the command it starts; the token must not be in it.
      test "Copilot's token is in the environment the CLI inherits, not on its command line" do
        command = Bridge.launch_command(adapter("copilot_cli"), mode: "interactive", model: nil, effort: nil)
        env, cli = command.split(" -- ", 2)

        assert_match(/\ACOPILOT_GITHUB_TOKEN="\$\(cat [^)]+\)" node /, env)
        assert_no_match(/TOKEN=/, cli)
        assert cli.start_with?("copilot --acp ")
      end

      test "each CLI is started over its own protocol" do
        commands = AgentCredentialsService.supported_agents.to_h do |agent_type|
          chat = adapter(agent_type).chat_command(mode: "interactive")
          [ agent_type, [ chat.dialect, chat.command ] ]
        end

        assert_equal [ "codex", "codex app-server" ], commands["codex"]
        assert_equal [ "acp", "agy acp --dangerously-skip-permissions" ], commands["antigravity_cli"]
        assert_equal [ "acp", "agent --force --disable-auto-update acp" ], commands["cursor_cli"]
        assert_equal [ "acp", "grok agent --always-approve stdio" ], commands["grok"]
        assert_equal [ "acp", "#{Agents::OpencodeAdapter::SESSION_LAUNCHER} acp" ], commands["opencode"]
        assert commands["gemini_cli"].last.end_with?("--yolo --acp")
      end

      test "the checks read the bridge's state and the error it stopped on" do
        stopped = Bridge::Status.parse({ state: "ready", error: "Usage limit reached", at: "2026-12-15T06:00:00Z" }.to_json)
        working = Bridge::Status.parse({ state: "working", error: nil }.to_json)

        assert_equal "Usage limit reached", stopped.stopped_on
        assert_nil working.stopped_on
        assert_nil Bridge::Status.parse("not json")
        assert_nil Bridge::Status.parse({ state: "dancing" }.to_json).state
      end

      test "the bridge's state comes from its state file, and nothing when the file is not there" do
        runtime = stub_container_runtime
        session = create(:terminal_session, user: @user, project: @project, session_type: "agent_session", interface: "chat",
                                            container_id: "ctr-bridge", state: "ready")
        runtime.answer_exec(Bridge.state_path(adapter("claude_code")), stdout: { state: "working" }.to_json)

        assert_equal "working", Bridge.state(session, runtime: runtime)

        runtime.answer_exec(Bridge.state_path(adapter("claude_code")), stdout: "", exit_code: 1)

        assert_nil Bridge.state(session, runtime: runtime)
      ensure
        cleanup_runtime_overrides
      end
    end

    # bridge.mjs itself, over a fake ACP agent (test/fixtures/files/chat_bridge): with no
    # terminal it takes a message a line.
    class BridgeScriptTest < ActiveSupport::TestCase
      AGENT = Rails.root.join("test/fixtures/files/chat_bridge/fake_acp_agent.mjs").to_s
      CODEX = Rails.root.join("test/fixtures/files/chat_bridge/fake_codex_app_server.mjs").to_s
      CLAUDE = Rails.root.join("test/fixtures/files/chat_bridge/fake_claude.mjs").to_s
      SCRIPT = Rails.root.join("app/services/sessions/chat/bridge.mjs").to_s

      setup do
        @dir = Dir.mktmpdir("chat-bridge")
        @prompt = File.join(@dir, "prompt")
        File.write(@prompt, "First message")
      end

      def start(*options, env: {})
        env = { "FAKE_ACP_LOG" => File.join(@dir, "agent-in.jsonl") }.merge(env)
        @stdin, @stdout, @wait = Open3.popen2(env, "node", SCRIPT, "--dialect", "acp", *options,
                                              "--dir", File.join(@dir, "chat"), "--", "node", AGENT)
      end

      teardown do
        Process.kill("TERM", @wait.pid) if @wait&.alive?
        @wait.join(5)
        FileUtils.remove_entry(@dir)
      end

      def events = File.readlines(File.join(@dir, "chat/events.jsonl")).map { |line| JSON.parse(line)["update"] }

      def wait_for(timeout: 10)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        until yield
          flunk "the bridge did not get there in #{timeout}s: #{@stdout.read_nonblock(65_536, exception: false)}" if
            Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          sleep 0.05
        end
      end

      def turns_ended = File.exist?(File.join(@dir, "chat/events.jsonl")) ? events.count { |u| u["sessionUpdate"] == "turn_end" } : 0

      test "sends the prompt file, then each line, one turn at a time, and records the conversation" do
        start("--prompt-file", @prompt)
        @stdin.puts "Second message"
        wait_for { turns_ended == 2 }

        entries = BridgeTranscript.parse(File.read(File.join(@dir, "chat/events.jsonl"))).entries

        assert_equal [ [ "message", "First message" ], [ "thinking", "Thinking it over." ], [ "tool", nil ],
                       [ "message", "You said: First message" ], [ "message", "Second message" ], [ "thinking", "Thinking it over." ],
                       [ "tool", nil ], [ "message", "You said: Second message" ] ],
                     entries.map { |e| e.values_at(:type, :text) }
        assert_equal [ "command", "ls", "done", "README.md" ], entries[2].values_at(:kind, :summary, :status, :output)
        assert_not File.exist?(@prompt)
      end

      test "sets the model it was given, grants what the agent asks, and keeps the conversation's id" do
        start("--model", "Fast", "--prompt-file", @prompt)
        wait_for { turns_ended == 1 }
        sent = File.readlines(File.join(@dir, "agent-in.jsonl")).map { |line| JSON.parse(line) }

        assert_equal({ "sessionId" => "fake-session-1", "configId" => "model", "value" => "fast" },
                     sent.find { |m| m["method"] == "session/set_config_option" }["params"])
        assert_equal({ "outcome" => { "outcome" => "selected", "optionId" => "yes-always" } }, sent.find { |m| m["id"] == 101 }["result"])
        assert_equal "fake-session-1", File.read(File.join(@dir, "chat/session-id"))
        state = JSON.parse(File.read(File.join(@dir, "chat/state.json")))

        assert_equal [ "ready", "fake-agent" ], [ state["state"], state.dig("agent", "name") ]
      end

      def state = JSON.parse(File.read(File.join(@dir, "chat/state.json")))

      # In a pseudo-terminal, as in the session's pane: only there does the bridge read keys, Escape included.
      def start_in_pane(dialect: "acp", agent: AGENT)
        env = { "FAKE_ACP_LOG" => File.join(@dir, "agent-in.jsonl"), "FAKE_CODEX_LOG" => File.join(@dir, "agent-in.jsonl") }
        out, @pane, pid = PTY.spawn(env, "node", SCRIPT, "--dialect", dialect, "--dir", File.join(@dir, "chat"), "--", "node", agent)
        @wait = Process.detach(pid)
        @stdout = StringIO.new
        Thread.new { out.each_char { |char| @stdout.write(char) } rescue Errno::EIO }
      end

      test "a turn stopped in the middle of a call shows the call failed, though the agent never said so" do
        start_in_pane
        wait_for { File.exist?(File.join(@dir, "chat/state.json")) && state["state"] == "ready" }
        @pane.write "Hang\r"
        wait_for { File.exist?(File.join(@dir, "chat/events.jsonl")) && events.any? { |u| u["sessionUpdate"] == "tool_call" } }
        @pane.write "\e"
        wait_for { turns_ended == 1 }

        call = BridgeTranscript.parse(File.read(File.join(@dir, "chat/events.jsonl"))).entries.find { |e| e[:type] == "tool" }

        assert_equal [ "sleep 90", "failed" ], call.values_at(:summary, :status)
      end

      test "Stop ends the commands Codex started in that turn, and leaves those of earlier turns running" do
        start_in_pane(dialect: "codex", agent: CODEX)
        wait_for { File.exist?(File.join(@dir, "chat/state.json")) && state["state"] == "ready" }
        @pane.write "Serve\r"
        wait_for { turns_ended == 1 && state["state"] == "ready" }
        @pane.write "Hang\r"
        wait_for { events.count { |u| u["sessionUpdate"] == "tool_call" } == 2 }
        @pane.write "\e"
        wait_for { turns_ended == 2 }
        wait_for { sent.any? { |m| m["method"] == "thread/backgroundTerminals/terminate" } }

        assert sent.find { |m| m["method"] == "initialize" }.dig("params", "capabilities", "experimentalApi")
        assert_equal [ { "threadId" => "thread-1", "processId" => "process-2" } ],
                     sent.select { |m| m["method"] == "thread/backgroundTerminals/terminate" }.map { |m| m["params"] }
      end

      def sent = File.readlines(File.join(@dir, "agent-in.jsonl")).map { |line| JSON.parse(line) }

      test "Claude Code's commands come described from its answer to initialize, without the ones of its own plumbing" do
        start_in_pane(dialect: "claude", agent: CLAUDE)
        wait_for { File.exist?(File.join(@dir, "chat/events.jsonl")) && events.any? { |u| u["sessionUpdate"] == "available_commands_update" } }
        wait_for { state["state"] == "ready" }
        @pane.write "Hello\r"
        wait_for { turns_ended == 1 }

        lists = events.select { |u| u["sessionUpdate"] == "available_commands_update" }.map { |u| u["availableCommands"] }

        assert_equal [ [ { "name" => "compact", "description" => "Clear the history but keep a summary", "hint" => "<instructions>" },
                         { "name" => "review", "description" => "Review a pull request" } ] ], lists
      end

      # Flow's checks read the error a turn ended on from the state file (Bridge::Status).
      test "keeps the error the last turn ended on until a turn goes well" do
        start("--prompt-file", @prompt)
        wait_for { turns_ended == 1 }
        @stdin.puts "Quota"
        wait_for { turns_ended == 2 }

        assert_equal [ "ready", "You have exhausted your daily quota on this model." ], state.values_at("state", "error")

        @stdin.puts "Again"
        wait_for { turns_ended == 3 }

        assert_equal [ "ready", nil ], state.values_at("state", "error")
      end

      test "tries again to start the conversation with the next message, after the agent refused it" do
        start(env: { "FAKE_ACP_REFUSE_FIRST" => "1" })
        wait_for { File.exist?(File.join(@dir, "chat/state.json")) && state["state"] == "ready" }

        assert_equal "The agent did not start a conversation: Authentication required", state["error"]

        @stdin.puts "Hello"
        wait_for { turns_ended == 1 }

        assert_equal [ "ready", nil, "fake-session-1" ], state.values_at("state", "error", "sessionId")
        assert_equal "You said: Hello", BridgeTranscript.parse(File.read(File.join(@dir, "chat/events.jsonl"))).entries.last[:text]
        sent = File.readlines(File.join(@dir, "agent-in.jsonl")).map { |line| JSON.parse(line)["method"] }
        assert_equal 1, sent.count("initialize")
        assert_equal 2, sent.count("session/new")
      end

      test "says when the agent has stopped in the middle of a turn" do
        start("--prompt-file", @prompt)
        wait_for { turns_ended == 1 }
        @stdin.puts "Quit"
        @wait.join(5)

        assert_includes @stdout.read, "  Error: the model is gone\n■ The agent stopped (exit code 3)."
        assert_equal "exited", JSON.parse(File.read(File.join(@dir, "chat/state.json")))["state"]
        notice = events.find { |e| e["sessionUpdate"] == "notice" }
        assert_equal [ "error", "The agent stopped (exit code 3)." ], notice.values_at("level", "text")
        assert_equal "error", events.last["stopReason"]
      end

      test "says nothing of the agent's exit when Flow is stopping the two of them" do
        start("--prompt-file", @prompt)
        wait_for { turns_ended == 1 }

        Process.kill("TERM", @wait.pid)
        @wait.join(5)

        assert_equal "exited", JSON.parse(File.read(File.join(@dir, "chat/state.json")))["state"]
        assert_nil events.find { |e| e["sessionUpdate"] == "notice" }
      end

      # The record of the conversation came back with the restored session: a replay of it is
      # not said again, even when it comes after the answer to session/load.
      test "goes on with a conversation it already has the record of, without recording it twice" do
        FileUtils.mkdir_p(File.join(@dir, "chat"))
        File.write(File.join(@dir, "chat/events.jsonl"),
                   { at: "2026-12-15T06:00:00.000Z", update: { sessionUpdate: "user_message_chunk", content: { type: "text", text: "Earlier message" } } }.to_json + "\n")
        start("--resume", "fake-session-1", "--prompt-file", @prompt)
        wait_for { turns_ended == 1 }

        sent = File.readlines(File.join(@dir, "agent-in.jsonl")).map { |line| JSON.parse(line) }

        assert_equal "fake-session-1", sent.find { |m| m["method"] == "session/load" }.dig("params", "sessionId")
        assert_nil sent.find { |m| m["method"] == "session/new" }
        texts = BridgeTranscript.parse(File.read(File.join(@dir, "chat/events.jsonl"))).entries.filter_map { |e| e[:text] }
        assert_equal [ "Earlier message", "First message", "Thinking it over.", "You said: First message" ], texts
      end
    end
  end
end
