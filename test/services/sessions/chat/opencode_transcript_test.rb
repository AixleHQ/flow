# frozen_string_literal: true

require "test_helper"

module Sessions
  module Chat
    class OpencodeTranscriptTest < ActiveSupport::TestCase
      def message_row(id, type, data, seq: 1) = { message: { id: id, session: "ses_1", type: type, seq: seq, data: data }, updated: 1 }.to_json + "\n"

      def part_row(message_id, ordinal, type, data)
        { part: { message: message_id, ordinal: ordinal, session: "ses_1", type: type, data: data }, updated: 1 }.to_json + "\n"
      end

      def call(name, input, status: "completed", content: [], metadata: {})
        { type: "tool", id: "call_#{name}", name: name, state: { status: status, input: input, content: content, metadata: metadata },
          time: { created: 1_797_263_118_670 } }
      end

      test "the person's words, then the reply's parts in order: text, thinking and calls" do
        jsonl = message_row("m1", "user", { time: { created: 1_797_263_118_670 }, text: "Fix count.py" }) +
                message_row("m2", "assistant", { content: [], finish: "tool-calls" }, seq: 2) +
                part_row("m2", 0, "reasoning", { type: "reasoning", text: "Run it first." }) +
                part_row("m2", 1, "tool", call("shell", { command: "python3 count.py", workdir: "/workspace" },
                                           content: [ { type: "text", text: "NameError" }, { type: "text", text: "Exit code: 1" } ],
                                           metadata: { exit: 1 })) +
                part_row("m2", 2, "text", { type: "text", text: "Fixed." })

        entries = OpencodeTranscript.parse(jsonl).entries

        assert_equal [ [ "message", "Fix count.py" ], [ "thinking", "Run it first." ], [ "tool", nil ], [ "message", "Fixed." ] ],
                     entries.map { |e| e.values_at(:type, :text) }
        assert_equal "2026-12-14T15:45:18.670Z", entries.first[:at]
        assert_equal [ "m2-1", "command", "python3 count.py", "failed", "NameError\nExit code: 1" ],
                     entries[2].values_at(:id, :kind, :summary, :status, :output)
      end

      test "a part written again is the same entry, as it now stands" do
        running = call("edit", { path: "count.py", oldString: "count_todo(", newString: "count_todos(" }, status: "running")
        done = running.merge(state: running[:state].merge(status: "completed", content: [ { type: "text", text: "Edited count.py" } ]))
        jsonl = part_row("m2", 0, "tool", running) + part_row("m2", 0, "tool", done)

        step = OpencodeTranscript.parse(jsonl).entries.sole

        assert_equal [ "write", "count.py", "-count_todo(\n+count_todos(", "done", "Edited count.py" ],
                     step.values_at(:kind, :summary, :diff, :status, :output)
      end

      test "a new file and a patch carry their change; the todo list is the plan" do
        patch = "--- a.rb\n+++ a.rb\n@@ -1 +1 @@\n-old\n+new\n"
        jsonl = part_row("m2", 0, "tool", call("write", { path: "summary.md", content: "- Ana\n" })) +
                part_row("m2", 1, "tool", call("apply_patch", { patchText: "…" }, metadata: { files: [ { file: "a.rb", patch: patch } ] })) +
                part_row("m2", 2, "tool", call("todowrite", { todos: [ { content: "Fix count.py", status: "completed", priority: "high" },
                                                                   { content: "Write summary.md", status: "in_progress", priority: "high" } ] }))

        write, patched, plan = OpencodeTranscript.parse(jsonl).entries

        assert_equal "+- Ana", write[:diff]
        assert_equal "-old\n+new", patched[:diff]
        assert_equal [ [ "Fix count.py", "completed" ], [ "Write summary.md", "in_progress" ] ], plan[:items].map { |i| i.values_at(:text, :status) }
      end

      test "a failed reply and a stopped turn are notices; a finished turn says nothing" do
        jsonl = message_row("m2", "assistant", { content: [], error: { name: "APIError", message: "Rate limit exceeded" } }, seq: 2) +
                message_row("m3", "idle", { outcome: "succeeded" }, seq: 3) +
                message_row("m4", "idle", { outcome: "aborted" }, seq: 4)

        assert_equal [ "Rate limit exceeded", "Stopped by the person." ], OpencodeTranscript.parse(jsonl).entries.map { |e| e[:text] }
      end
    end
  end
end
