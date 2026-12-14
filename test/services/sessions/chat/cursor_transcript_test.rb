# frozen_string_literal: true

require "test_helper"

module Sessions
  module Chat
    class CursorTranscriptTest < ActiveSupport::TestCase
      def row(index, role, content, chat: "chat-1") = { chat: chat, index: index, message: { role: role, content: content } }.to_json + "\n"

      def called(id, name, args) = { type: "tool-call", toolCallId: id, toolName: name, args: args }

      def answered(id, name, text) = { type: "tool-result", toolCallId: id, toolName: name, result: text }

      test "the person's query, the reply's parts and each call settled by its result" do
        shell = "Exit code: 1\n\nCommand output:\n\n```\nNameError\n```\n\nCommand completed in 40 ms."
        jsonl = row(0, "user", [ { type: "text", text: "<user_info>OS: linux</user_info>" } ]) +
                row(1, "user", [ { type: "text", text: "<timestamp>Monday</timestamp>\n<user_query>\nFix count.py\n</user_query>" } ]) +
                row(2, "assistant", [ { type: "reasoning", text: "Run it first." },
                                      called("c1", "Shell", { command: "python3 count.py", description: "Run count.py" }),
                                      called("c2", "StrReplace", { path: "count.py", old_string: "count_todo(", new_string: "count_todos(" }) ]) +
                row(3, "tool", [ answered("c1", "Shell", shell), answered("c2", "StrReplace", "The file count.py has been updated.") ]) +
                row(4, "assistant", [ { type: "text", text: "Fixed." } ])

        entries = CursorTranscript.parse(jsonl).entries

        assert_equal [ [ "message", "Fix count.py" ], [ "thinking", "Run it first." ], [ "tool", nil ], [ "tool", nil ], [ "message", "Fixed." ] ],
                     entries.map { |e| e.values_at(:type, :text) }
        assert_equal [ "command", "Run count.py", "python3 count.py", "failed", "NameError" ],
                     entries[2].values_at(:kind, :summary, :detail, :status, :output)
        assert_equal [ "write", "count.py", "-count_todo(\n+count_todos(", "done" ], entries[3].values_at(:kind, :summary, :diff, :status)
      end

      test "an MCP call is named by its server and tool; a schema lookup is not a step; an error result failed" do
        jsonl = row(0, "assistant", [ called("g1", "GetDynamicTools", { namespace: "aixle-tools", toolName: "finish_session" }),
                                      called("d1", "CallDynamicTool", { namespace: "aixle-tools", toolName: "finish_session",
                                                                        arguments: { summary: "Done" } }) ]) +
                row(1, "tool", [ answered("g1", "GetDynamicTools", "{}"), answered("d1", "CallDynamicTool", "Error: Tool execution error") ])

        parsed = CursorTranscript.parse(jsonl)

        assert_equal [ [ "mcp__aixle-tools__finish_session", "failed" ] ], parsed.entries.map { |e| e.values_at(:name, :status) }
        assert_empty parsed.updates
      end

      test "a call to a tool the CLI does not have failed" do
        jsonl = row(0, "assistant", [ called("p1", "page_reply", { text: "Hi" }) ]) +
                row(1, "tool", [ answered("p1", "page_reply", "Tool not found: page_reply. Available tools: Shell") ])

        assert_equal "failed", CursorTranscript.parse(jsonl).entries.sole[:status]
      end

      test "a summarized chat is a notice, and a rewind takes back what this piece read and asks for a whole read" do
        jsonl = row(0, "user", [ { type: "text", text: "<user_query>First</user_query>" } ]) +
                row(1, "user", [ { type: "text", text: "<user_query>Second</user_query>" } ]) +
                { chat: "chat-1", rewind: 1 }.to_json + "\n" +
                row(1, "user", [ { type: "text", text: "<summary_content>We fixed count.py.</summary_content>" } ])

        parsed = CursorTranscript.parse(jsonl)

        assert parsed.reread
        assert_equal [ "First", "The earlier part of the conversation was summarized to free up memory." ], parsed.entries.map { |e| e[:text] }
      end
    end
  end
end
