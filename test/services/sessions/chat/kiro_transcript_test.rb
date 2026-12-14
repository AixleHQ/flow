# frozen_string_literal: true

require "test_helper"

module Sessions
  module Chat
    class KiroTranscriptTest < ActiveSupport::TestCase
      def row(payload, id: SecureRandom.uuid)
        { id: id, timestamp: "2026-12-14T10:00:00.000Z", payload: payload }.to_json + "\n"
      end

      # A thought Kiro hides is written as "...".
      test "reads what was said and thought" do
        jsonl = row({ type: "user", content: "Fix the build", source: "chat" }, id: "r1") +
                row({ type: "assistant", content: "Looking at the logs.", operationType: "Reasoning" }, id: "r2") +
                row({ type: "assistant", content: "Fixed.", operationType: "Say" }, id: "r3") +
                row({ type: "assistant", content: "...", operationType: "Reasoning" }, id: "r4")

        assert_equal [ [ "r1", "message", "user" ], [ "r2", "thinking", nil ], [ "r3", "message", "agent" ] ],
                     KiroTranscript.parse(jsonl).entries.map { |e| e.values_at(:id, :type, :role) }
      end

      test "a call is named by its tool and settled by its result" do
        jsonl = row({ type: "tool_call", toolCallId: "tc1", toolName: "execute_bash", status: "pending", title: "Run Command",
                      args: { command: "make test", description: "Run the tests" } }) +
                row({ type: "tool_result", toolCallId: "tc1", content: "2 failures", success: false, status: "completed",
                      title: "Run the tests", kind: "execute", actionType: "run_command" })

        step = KiroTranscript.parse(jsonl).entries.sole

        assert_equal [ "command", "execute_bash", "Run the tests", "make test", "failed", "2 failures" ],
                     step.values_at(:kind, :name, :summary, :detail, :status, :output)
      end

      test "an edit and a new file carry their change" do
        jsonl = row({ type: "tool_call", toolCallId: "e1", toolName: "str_replace", status: "pending", title: "Replace in File",
                      args: { path: "/workspace/app.rb", oldStr: "count_todo(", newStr: "count_todos(" } }) +
                row({ type: "tool_call", toolCallId: "w1", toolName: "fs_write", status: "pending", title: "Write File",
                      args: { path: "/workspace/summary.md", text: "- Ana: invoice\n- Ben: tests\n" } })

        edit, write = KiroTranscript.parse(jsonl).entries

        assert_equal [ "write", "/workspace/app.rb", "-count_todo(\n+count_todos(" ], edit.values_at(:kind, :summary, :diff)
        assert_equal [ "write", "+- Ana: invoice\n+- Ben: tests" ], write.values_at(:kind, :diff)
      end

      test "a tool it does not know takes its kind from the result" do
        jsonl = row({ type: "tool_call", toolCallId: "x1", toolName: "lookup_symbol", status: "pending", title: "Look up symbol",
                      args: { path: "/workspace/app.rb" } }) +
                row({ type: "tool_result", toolCallId: "x1", content: "line 4", success: true, kind: "read", actionType: "read_files" })

        assert_equal [ "read", "done" ], KiroTranscript.parse(jsonl).entries.sole.values_at(:kind, :status)
      end

      test "a result whose call came in an earlier piece is an update, and a helper is one step" do
        jsonl = row({ type: "tool_result", toolCallId: "tc0", content: "ok", success: true }) +
                row({ type: "sub_agent_start", subSessionId: "sub1", subAgentName: "researcher",
                      explanation: "Find the failing test", prompt: "Look in test/" }) +
                row({ type: "sub_agent_complete", subSessionId: "sub1", status: "success", response: "test/a_test.rb" })

        parsed = KiroTranscript.parse(jsonl)

        assert_equal [ { id: "tc0", status: "done", output: "ok" } ], parsed.updates
        assert_equal [ "agent", "Find the failing test", "done", "test/a_test.rb" ],
                     parsed.entries.sole.values_at(:kind, :summary, :status, :output)
      end

      test "an error the CLI showed is a notice; its other metadata is not" do
        jsonl = row({ type: "session_metadata", key: "contextUsage", value: { usagePercentage: 12.5 } }) +
                row({ type: "session_metadata", key: "displayError", value: { message: "The model is under high load" } })

        assert_equal [ [ "notice", "The model is under high load" ] ], KiroTranscript.parse(jsonl).entries.map { |e| e.values_at(:type, :text) }
      end
    end
  end
end
