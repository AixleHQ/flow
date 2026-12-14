# frozen_string_literal: true

require "test_helper"

module Sessions
  module Chat
    class GrokTranscriptTest < ActiveSupport::TestCase
      def update(fields, at: 1_765_706_400)
        { timestamp: at, method: "session/update", params: { sessionId: "s1", update: fields } }.to_json + "\n"
      end

      def said(kind, text) = update({ sessionUpdate: kind, content: { type: "text", text: text } })

      test "streamed chunks of one message are one message, marked so a split one is joined again" do
        jsonl = said("user_message_chunk", "Fix the build") +
                said("agent_thought_chunk", "Start ") + said("agent_thought_chunk", "with make.") +
                said("agent_message_chunk", "Fix") + said("agent_message_chunk", "ed.")

        entries = GrokTranscript.parse(jsonl).entries

        assert_equal [ [ "message", "user", "Fix the build" ], [ "thinking", nil, "Start with make." ], [ "message", "agent", "Fixed." ] ],
                     entries.map { |e| e.values_at(:type, :role, :text) }
        assert entries.all? { |e| e[:chunk] }
        assert_equal entries.map { |e| e[:id] }, GrokTranscript.parse(jsonl).entries.map { |e| e[:id] }
      end

      test "a call settles through its updates, with the diff the edit carried" do
        jsonl = update({ sessionUpdate: "tool_call", toolCallId: "c1", title: "search_replace", kind: "edit", status: "pending",
                         rawInput: { file_path: "app/a.rb", old_string: "a", new_string: "b" } }) +
                update({ sessionUpdate: "tool_call_update", toolCallId: "c1", status: "completed",
                         content: [ { type: "diff", path: "app/a.rb", oldText: "a", newText: "b" } ] }) +
                update({ sessionUpdate: "tool_call_update", toolCallId: "c0", status: "failed",
                         content: [ { type: "content", content: { type: "text", text: "exit 1" } } ] })

        parsed = GrokTranscript.parse(jsonl)

        assert_equal [ "write", "app/a.rb", "-a\n+b", "done" ], parsed.entries.sole.values_at(:kind, :summary, :diff, :status)
        assert_equal [ { id: "c0", status: "failed", output: "exit 1" } ], parsed.updates
      end

      test "a command shows its script, and an update without a status keeps the call running" do
        jsonl = update({ sessionUpdate: "tool_call", toolCallId: "c1", title: "run_terminal_cmd", kind: "execute", status: "pending",
                         rawInput: { command: "make test", description: "Run the tests" } }) +
                update({ sessionUpdate: "tool_call_update", toolCallId: "c1",
                         content: [ { type: "content", content: { type: "text", text: "ok 12" } } ] })

        assert_equal [ "command", "Run the tests", "make test", "running", "ok 12" ],
                     GrokTranscript.parse(jsonl).entries.sole.values_at(:kind, :summary, :detail, :status, :output)
      end

      # The shape Grok Build writes: its own name and kind in `_meta`, ACP's kind on the first update.
      test "a call is typed by the CLI's own kind, and an MCP call through use_tool is named by its server and tool" do
        meta = ->(name, kind) { { "x.ai/tool" => { version: 1, name: name, kind: kind, namespace: "grok_build" } } }
        jsonl = update({ sessionUpdate: "tool_call", toolCallId: "c0", title: "search_tool", rawInput: { query: "page_reply" },
                         _meta: meta.("search_tool", "search_tool") }) +
                update({ sessionUpdate: "tool_call_update", toolCallId: "c0", status: "completed",
                         content: [ { type: "content", content: { type: "text", text: "1 tool" } } ] }) +
                update({ sessionUpdate: "tool_call", toolCallId: "c1", title: "read_file", rawInput: { target_file: "/workspace/a.md" },
                         _meta: meta.("read_file", "read") }) +
                update({ sessionUpdate: "tool_call", toolCallId: "c2", title: "use_tool",
                         rawInput: { tool_name: "aixle-tools__page_reply", tool_input: { text: "Hi" } },
                         _meta: meta.("use_tool", "use_tool") }) +
                update({ sessionUpdate: "turn_completed", stop_reason: "cancelled" })

        parsed = GrokTranscript.parse(jsonl)

        assert_equal [ [ "tool", "read_file", "read", "/workspace/a.md" ], [ "tool", "mcp__aixle-tools__page_reply", "other", nil ],
                       [ "notice", nil, nil, nil ] ], parsed.entries.map { |e| e.values_at(:type, :name, :kind, :summary) }
        assert_equal "Stopped by the person.", parsed.entries.last[:text]
        assert_empty parsed.updates
      end

      test "the plan is its entries, each with its status" do
        jsonl = update({ sessionUpdate: "plan", entries: [ { content: "Read the notes", status: "completed" },
                                                           { content: "Fix the bug", status: "in_progress" } ] })

        assert_equal [ [ "Read the notes", "completed" ], [ "Fix the bug", "in_progress" ] ],
                     GrokTranscript.parse(jsonl).entries.sole[:items].map { |i| i.values_at(:text, :status) }
      end
    end
  end
end
