# frozen_string_literal: true

require "test_helper"

module Sessions
  module Chat
    class CodexTranscriptTest < ActiveSupport::TestCase
      def completed(item, at: "2026-12-14T10:00:01.000Z")
        { timestamp: at, type: "event_msg", payload: { type: "item_completed", turn_id: "t1", item: item } }.to_json + "\n"
      end

      def event(payload) = { timestamp: "2026-12-14T10:00:09.000Z", type: "event_msg", payload: payload }.to_json + "\n"

      test "a line of a shape the parser does not know is passed over, not the rest with it" do
        jsonl = completed({ type: "McpToolCall", id: "i1", server: "s", tool: "t", status: "failed", error: "boom" }) +
                completed({ type: "AgentMessage", id: "i2", content: [ { type: "Text", text: "Done." } ] })

        assert_equal [ "Done." ], CodexTranscript.parse(jsonl).entries.map { |e| e[:text] }
      end

      test "reads the turn from its completed items and leaves the model's own copy alone" do
        jsonl = completed({ type: "UserMessage", id: "i0", content: [ { type: "text", text: "<environment_context>cwd</environment_context>" } ] }) +
                completed({ type: "UserMessage", id: "i1", content: [ { type: "text", text: "Fix the build" } ] }) +
                { type: "response_item", payload: { type: "message", role: "user", content: [ { type: "input_text", text: "Fix the build" } ] } }.to_json + "\n" +
                completed({ type: "Reasoning", id: "i2", summary_text: [ "**Plan**", "Run make." ], raw_content: [] }) +
                completed({ type: "AgentMessage", id: "i3", content: [ { type: "Text", text: "Fixed." } ], phase: "final_answer" })

        entries = CodexTranscript.parse(jsonl).entries

        assert_equal [ [ "message", "user", "Fix the build" ], [ "thinking", nil, "**Plan**\n\nRun make." ],
                       [ "message", "agent", "Fixed." ] ], entries.map { |e| e.values_at(:type, :role, :text) }
      end

      test "a command shows its script, and what Codex read it as" do
        jsonl = completed({ type: "CommandExecution", id: "c1", command: [ "/bin/bash", "-lc", "make test" ],
                            parsed_cmd: [ { type: "unknown", cmd: "make test" } ], status: "completed",
                            aggregated_output: "1 failure", exit_code: 2 }) +
                completed({ type: "CommandExecution", id: "c2", command: [ "/bin/bash", "-lc", "cat app/a.rb" ],
                            parsed_cmd: [ { type: "read", cmd: "cat app/a.rb", name: "a.rb", path: "app/a.rb" } ],
                            status: "completed", aggregated_output: "class A", exit_code: 0 })

        make, cat = CodexTranscript.parse(jsonl).entries

        assert_equal [ "command", "make test", "make test", "failed", "1 failure" ],
                     make.values_at(:kind, :summary, :detail, :status, :output)
        assert_equal [ "read", "app/a.rb", "done" ], cat.values_at(:kind, :summary, :status)
      end

      test "a patch is one step per file, with its changed lines" do
        jsonl = completed({ type: "FileChange", id: "f1", status: "completed", changes: {
          "app/a.rb" => { type: "update", unified_diff: "--- a/app/a.rb\n+++ b/app/a.rb\n@@ -1 +1 @@\n-old\n+new\n" },
          "app/b.rb" => { type: "add", content: "one\ntwo\n" }
        } })

        update, add = CodexTranscript.parse(jsonl).entries

        assert_equal [ "f1-0", "apply_patch", "app/a.rb", "-old\n+new" ], update.values_at(:id, :name, :summary, :diff)
        assert_equal [ "create", "+one\n+two" ], add.values_at(:name, :diff)
      end

      test "an MCP call is named the way the chat names MCP tools" do
        jsonl = completed({ type: "McpToolCall", id: "m1", server: "aixle-tools", tool: "finish_session",
                            arguments: { summary: "done" }, status: "completed",
                            result: { content: [ { type: "text", text: "Session finished" } ], isError: false } })

        call = CodexTranscript.parse(jsonl).entries.sole

        assert_equal [ "mcp__aixle-tools__finish_session", "done", "Session finished" ], call.values_at(:name, :status, :output)
      end

      test "a stopped turn and a failed one are said" do
        jsonl = event({ type: "turn_aborted", turn_id: "t1", reason: "interrupted" }) +
                event({ type: "task_complete", turn_id: "t2", error: { message: "Rate limit reached" } }) +
                event({ type: "task_complete", turn_id: "t3" })

        assert_equal [ "Stopped by the person.", "Rate limit reached" ], CodexTranscript.parse(jsonl).entries.map { |e| e[:text] }
      end
    end
  end
end
