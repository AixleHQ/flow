# frozen_string_literal: true

require "test_helper"

module Sessions
  module Chat
    class GeminiTranscriptTest < ActiveSupport::TestCase
      HEADER = { sessionId: "s1", projectHash: "h", startTime: "2026-12-14T10:00:00Z", kind: "main" }.to_json + "\n"

      def line(record) = record.to_json + "\n"

      def edit_call(status)
        { id: "tc1", name: "replace", status: status, timestamp: "2026-12-14T10:00:03Z",
          args: { file_path: "/workspace/app/a.rb", old_string: "a", new_string: "b" },
          resultDisplay: { fileDiff: "--- a.rb\n+++ a.rb\n@@ -1 +1 @@\n-a\n+b\n", fileName: "a.rb" } }
      end

      test "a changed line that starts with dashes is part of the diff, not its header" do
        call = edit_call("success").merge(resultDisplay: { fileDiff: "--- a.sql\n+++ a.sql\n@@ -1 +1 @@\n--- old note\n+-- new note\n" })
        jsonl = line({ id: "g1", timestamp: "2026-12-14T10:00:02Z", type: "gemini", content: "", toolCalls: [ call ] })

        assert_equal "--- old note\n+-- new note", GeminiTranscript.parse(jsonl).entries.sole[:diff]
      end

      test "a message written again as its calls settle is read once, as its last copy" do
        reply = { id: "g1", timestamp: "2026-12-14T10:00:02Z", type: "gemini", content: "Editing.",
                  thoughts: [ { subject: "Plan", description: "Swap the letter." } ] }
        jsonl = HEADER + line({ id: "u1", timestamp: "2026-12-14T10:00:01Z", type: "user", content: [ { text: "Fix a.rb" } ] }) +
                line(reply.merge(toolCalls: [ edit_call("executing") ])) +
                line(reply.merge(toolCalls: [ edit_call("success") ])) +
                line({ "$set" => { lastUpdated: "2026-12-14T10:00:04Z" } })

        parsed = GeminiTranscript.parse(jsonl)

        assert_equal [ [ "message", "Fix a.rb" ], [ "thinking", "**Plan**\nSwap the letter." ], [ "message", "Editing." ],
                       [ "tool", "/workspace/app/a.rb" ] ], parsed.entries.map { |e| [ e[:type], e[:text] || e[:summary] ] }
        assert_equal [ "write", "-a\n+b", "done" ], parsed.entries.last.values_at(:kind, :diff, :status)
        assert_not parsed.reread
      end

      test "the session context Gemini writes as the first user message is not the person's" do
        jsonl = HEADER +
                line({ id: "u0", timestamp: "2026-12-14T10:00:00Z", type: "user",
                       content: [ { text: "<session_context>\nThis is the Gemini CLI.\n</session_context>" } ] }) +
                line({ id: "u1", timestamp: "2026-12-14T10:00:01Z", type: "user", content: [ { text: "Fix a.rb" } ] })

        assert_equal [ "Fix a.rb" ], GeminiTranscript.parse(jsonl).entries.map { |e| e[:text] }
      end

      test "a rewind takes back the message it names and everything after, and asks for the whole transcript again" do
        jsonl = HEADER + line({ id: "u1", type: "user", content: "First" }) +
                line({ id: "g1", type: "gemini", content: "One" }) +
                line({ id: "u2", type: "user", content: "Second" }) +
                line({ id: "g2", type: "gemini", content: "Two" }) +
                line({ "$rewindTo" => "u2" }) +
                line({ id: "u3", type: "user", content: "Instead" })

        parsed = GeminiTranscript.parse(jsonl)

        assert_equal %w[First One Instead], parsed.entries.map { |e| e[:text] }
        assert parsed.reread
      end

      test "a todo list is a plan and an MCP call takes the chat's MCP name" do
        jsonl = line({ id: "g1", type: "gemini", content: "", toolCalls: [
          { id: "p1", name: "write_todos", status: "success", args: { todos: [ { description: "Fix a.rb", status: "in_progress" } ] } },
          { id: "m1", name: "mcp_aixle-tools_finish_session", status: "error", args: {},
            result: [ { functionResponse: { response: { error: "Not allowed" } } } ] }
        ] })

        plan, call = GeminiTranscript.parse(jsonl).entries

        assert_equal [ { text: "Fix a.rb", status: "in_progress" } ], plan[:items]
        assert_equal [ "mcp__aixle-tools__finish_session", "failed", "Not allowed" ], call.values_at(:name, :status, :output)
      end
    end
  end
end
