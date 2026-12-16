# frozen_string_literal: true

require "test_helper"

module Sessions
  module Chat
    # The shapes are those the CLIs sent the bridge over ACP, and those its Claude Code and
    # Codex dialects write, as recorded on live sessions.
    class BridgeTranscriptTest < ActiveSupport::TestCase
      def line(fields, at: "2026-12-15T06:00:00.000Z") = { at: at, update: fields }.to_json + "\n"

      def said(kind, text) = line({ sessionUpdate: kind, content: { type: "text", text: text } })

      test "the person's message, then the agent's streamed thinking and answer, each joined into one entry" do
        jsonl = said("user_message_chunk", "Fix the build") +
                said("agent_thought_chunk", "Start ") + said("agent_thought_chunk", "with make.") +
                said("agent_message_chunk", "Fix") + said("agent_message_chunk", "ed.") +
                line({ sessionUpdate: "turn_end", stopReason: "end_turn" })

        entries = BridgeTranscript.parse(jsonl).entries

        assert_equal [ [ "message", "user", "Fix the build" ], [ "thinking", nil, "Start with make." ], [ "message", "agent", "Fixed." ] ],
                     entries.map { |e| e.values_at(:type, :role, :text) }
        assert_equal entries.map { |e| e[:id] }, BridgeTranscript.parse(jsonl).entries.map { |e| e[:id] }
      end

      test "a read carries the commands the CLI last listed, by name without the slash, and none it could not name" do
        first = line({ sessionUpdate: "available_commands_update", availableCommands: [ { name: "compact" } ] })
        last = line({ sessionUpdate: "available_commands_update",
                      availableCommands: [ { name: "/review", description: "Review the changes", hint: "instructions" },
                                           { name: "memory show", description: " " }, { name: "" }, { description: "nameless" },
                                           { name: "review" } ] })

        assert_equal [ { name: "review", description: "Review the changes", hint: "instructions" },
                       { name: "memory show", description: nil, hint: nil } ],
                     BridgeTranscript.parse(first + said("user_message_chunk", "Hi") + last).commands
        assert_nil BridgeTranscript.parse(said("user_message_chunk", "Hi")).commands
      end

      test "two messages of the person in a row stay two" do
        jsonl = said("user_message_chunk", "One") + said("user_message_chunk", "Two")

        assert_equal %w[One Two], BridgeTranscript.parse(jsonl).entries.map { |e| e[:text] }
      end

      test "a call named in the bridge's own _meta, as the Claude Code and Codex dialects write it" do
        jsonl = line({ sessionUpdate: "tool_call", toolCallId: "t1", title: "Run the tests", kind: "execute", status: "pending",
                       rawInput: { command: "make test", description: "Run the tests" },
                       _meta: { aixle: { name: "Bash", kind: "command" } } }) +
                line({ sessionUpdate: "tool_call_update", toolCallId: "t1", status: "completed",
                       content: [ { type: "content", content: { type: "text", text: "ok 12" } } ] })

        assert_equal [ "command", "Bash", "Run the tests", "make test", "done", "ok 12" ],
                     BridgeTranscript.parse(jsonl).entries.sole.values_at(:kind, :name, :summary, :detail, :status, :output)
      end

      test "an edit shows its diff, from the old and new text or from a unified diff" do
        jsonl = line({ sessionUpdate: "tool_call", toolCallId: "e1", title: "Edit app/a.rb", kind: "edit", status: "completed",
                       rawInput: { file_path: "app/a.rb" },
                       content: [ { type: "diff", path: "app/a.rb", oldText: "a", newText: "b" } ] }) +
                line({ sessionUpdate: "tool_call", toolCallId: "e2", title: "Edit app/b.rb", kind: "edit", status: "completed",
                       rawInput: { path: "app/b.rb" },
                       content: [ { type: "diff", path: "app/b.rb", unified: "--- a/app/b.rb\n+++ b/app/b.rb\n@@ -1 +1 @@\n-x\n+y\n" } ] })

        assert_equal [ [ "write", "app/a.rb", "-a\n+b" ], [ "write", "app/b.rb", "-x\n+y" ] ],
                     BridgeTranscript.parse(jsonl).entries.map { |e| e.values_at(:kind, :summary, :diff) }
      end

      # Antigravity 1.5.22 names the call and gives its arguments beside ACP's fields.
      test "a call named beside the ACP fields, with its arguments under args" do
        jsonl = line({ sessionUpdate: "tool_call", toolCallId: "a1", title: "List the workspace", kind: "execute", status: "in_progress",
                       name: "run_command", args: { CommandLine: "ls -a", toolSummary: "List the workspace" } })

        assert_equal [ "command", "run_command", "List the workspace", "ls -a", "running" ],
                     BridgeTranscript.parse(jsonl).entries.sole.values_at(:kind, :name, :summary, :detail, :status)
      end

      # Cursor sends the command in a later update than the call, and its output as rawOutput.
      test "a command that arrives in a later update fills the call in" do
        jsonl = line({ sessionUpdate: "tool_call", toolCallId: "c1", title: "Terminal", kind: "execute", status: "pending" }) +
                line({ sessionUpdate: "tool_call_update", toolCallId: "c1", title: "`ls -a /workspace`",
                       rawInput: { command: "ls -a /workspace" } }) +
                line({ sessionUpdate: "tool_call_update", toolCallId: "c1", status: "completed",
                       rawOutput: { stdout: "README.md\n", exitCode: 0 } })

        assert_equal [ "command", "ls -a /workspace", "ls -a /workspace", "done", "README.md\n" ],
                     BridgeTranscript.parse(jsonl).entries.sole.values_at(:kind, :summary, :detail, :status, :output)
      end

      # OpenCode 2.4.6 names the tool first and gives its command, and a title from it, in the next update.
      test "a call first known by its tool's name is summarized by what a later update says it acts on" do
        jsonl = line({ sessionUpdate: "tool_call", toolCallId: "o1", name: "shell", title: "shell", kind: "execute", status: "pending",
                       rawInput: { cwd: "/workspace" } }) +
                line({ sessionUpdate: "tool_call_update", toolCallId: "o1", status: "in_progress", title: "ls -a /workspace",
                       rawInput: { command: "ls -a /workspace", cwd: "/workspace" } }) +
                line({ sessionUpdate: "tool_call_update", toolCallId: "o1", status: "completed", title: "Listed",
                       content: [ { type: "content", content: { type: "text", text: ".\n..\n" } } ],
                       rawOutput: { metadata: { exit: 0 } } })

        assert_equal [ "shell", "ls -a /workspace", "ls -a /workspace", "done", ".\n..\n" ],
                     BridgeTranscript.parse(jsonl).entries.sole.values_at(:name, :summary, :detail, :status, :output)
      end

      test "an MCP call is named by its server and tool, and Grok's tool search is left out" do
        meta = ->(name, kind) { { "x.ai/tool" => { name: name, kind: kind } } }
        jsonl = line({ sessionUpdate: "tool_call", toolCallId: "g0", title: "search_tool", _meta: meta.("search_tool", "search_tool") }) +
                line({ sessionUpdate: "tool_call_update", toolCallId: "g0", status: "completed" }) +
                line({ sessionUpdate: "tool_call", toolCallId: "g1", title: "use_tool", _meta: meta.("use_tool", "other"),
                       rawInput: { tool_name: "aixle-tools__page_reply", tool_input: { text: "hi" } } }) +
                line({ sessionUpdate: "tool_call", toolCallId: "o1", title: "@aixle-tools/finish_session", status: "pending" })

        parsed = BridgeTranscript.parse(jsonl)

        assert_equal %w[mcp__aixle-tools__page_reply mcp__aixle-tools__finish_session], parsed.entries.map { |e| e[:name] }
        assert_empty parsed.updates
      end

      # Each CLI's own name for a call to Flow's tools, as each sent it on our pins.
      test "a call to an MCP server's tool is named by its server and tool, however the CLI names it" do
        call = ->(id, fields) { line({ sessionUpdate: "tool_call", toolCallId: id, kind: "other", status: "in_progress" }.merge(fields)) }
        jsonl = call.("antigravity", name: "mcp_aixle-tools_finish_session", title: "Run mcp_aixle-tools_finish_session",
                                     rawInput: { note: "probe", toolSummary: "Finish session probe" }) +
                call.("gemini", title: "finish_session (aixle-tools MCP Server)",
                                content: [ { type: "content", content: { type: "text", text: %({"note":"probe"}) } } ]) +
                call.("opencode", name: "aixle-tools_finish_session", title: "aixle-tools_finish_session", rawInput: { note: "probe" }) +
                call.("copilot", title: "aixle-tools-finish_session", rawInput: { note: "probe" }) +
                call.("cursor", title: "MCP: tool", status: "pending", rawInput: {}) +
                line({ sessionUpdate: "tool_call_update", toolCallId: "cursor", title: "aixle-tools: finish_session",
                       rawInput: { providerIdentifier: "aixle-tools", toolName: "finish_session", args: { note: "probe" } } })

        entries = BridgeTranscript.parse(jsonl).entries

        assert_equal [ "mcp__aixle-tools__finish_session" ] * 5, entries.map { |e| e[:name] }
        assert_equal [ "Finish session probe", nil, nil, nil, nil ], entries.map { |e| e[:summary] }
        assert_equal [ nil, nil, nil, nil, nil ], entries.map { |e| e[:output] }
        assert entries.drop(1).all? { |e| e[:detail] == JSON.pretty_generate({ "note" => "probe" }) }, entries.map { |e| e[:detail] }.inspect
      end

      test "a tool of the CLI's own keeps its name" do
        jsonl = line({ sessionUpdate: "tool_call", toolCallId: "k1", title: "read_file", kind: "read", status: "pending",
                       rawInput: { path: "a.rb" } }) +
                line({ sessionUpdate: "tool_call", toolCallId: "k2", title: "report_intent", kind: "other", status: "pending" })

        assert_equal %w[read_file report_intent], BridgeTranscript.parse(jsonl).entries.map { |e| e[:name] }
      end

      test "an update for a call an earlier read had is passed on as the call's result" do
        jsonl = line({ sessionUpdate: "tool_call_update", toolCallId: "x1", status: "failed",
                       content: [ { type: "content", content: { type: "text", text: "exit 1" } } ] })

        assert_equal [ { id: "x1", status: "failed", output: "exit 1" } ], BridgeTranscript.parse(jsonl).updates
      end

      test "how a turn ended: a stop, a limit, an error, a summary of the conversation" do
        jsonl = line({ sessionUpdate: "turn_end", stopReason: "cancelled" }) +
                line({ sessionUpdate: "turn_end", stopReason: "max_tokens" }) +
                line({ sessionUpdate: "notice", level: "error", text: "The agent stopped (exit code 1)." }) +
                line({ sessionUpdate: "notice", level: "info", kind: "compacted", text: "Compacted." }) +
                line({ sessionUpdate: "notice", level: "warning", text: "The agent did not take the model \"x\"." }) +
                line({ sessionUpdate: "turn_end", stopReason: "end_turn" })

        assert_equal [ Transcript::STOPPED_TEXT, "The turn ended early: the answer reached its length limit.",
                       "The agent stopped (exit code 1).", Transcript::SUMMARIZED_TEXT, "The agent did not take the model \"x\"." ],
                     BridgeTranscript.parse(jsonl).entries.map { |e| e[:text] }
      end

      test "a plan is its list of steps" do
        jsonl = line({ sessionUpdate: "plan", entries: [ { content: "Read", status: "completed" }, { content: "Write", status: "in_progress" } ] })

        assert_equal [ { text: "Read", status: "completed" }, { text: "Write", status: "in_progress" } ],
                     BridgeTranscript.parse(jsonl).entries.sole[:items]
      end

      test "what Aixle typed into the agent reads as a notice" do
        jsonl = said("user_message_chunk", "New message on the page:\nhello")

        assert_equal [ "notice", "A visitor wrote on the page." ], BridgeTranscript.parse(jsonl).entries.sole.values_at(:type, :text)
      end

      test "the line filter keeps the conversation and the CLI's commands, and drops the bridge's bookkeeping" do
        pattern = Regexp.new(BridgeTranscript.line_pattern)

        assert_match pattern, said("agent_message_chunk", "hi")
        assert_match pattern, line({ sessionUpdate: "turn_end", stopReason: "end_turn" })
        assert_match pattern, line({ sessionUpdate: "available_commands_update", availableCommands: [] })
        assert_no_match pattern, line({ sessionUpdate: "usage", inputTokens: 1 })
        assert_no_match pattern, line({ sessionUpdate: "current_mode_update", currentModeId: "default" })
      end

      test "only the bridge's stored file is its transcript" do
        assert BridgeTranscript.stored?(Bridge::LOG_NAME)
        assert_not BridgeTranscript.stored?("events.jsonl")
      end
    end
  end
end
