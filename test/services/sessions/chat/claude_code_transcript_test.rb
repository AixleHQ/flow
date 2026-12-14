# frozen_string_literal: true

require "test_helper"

module Sessions
  module Chat
    class ClaudeCodeTranscriptTest < ActiveSupport::TestCase
      def line(hash) = "#{hash.to_json}\n"

      def user(content, **extra)
        line({ type: "user", uuid: SecureRandom.uuid, timestamp: "2026-12-14T10:00:00Z",
               message: { role: "user", content: content } }.merge(extra))
      end

      def assistant(id, block, **extra)
        line({ type: "assistant", uuid: SecureRandom.uuid, timestamp: "2026-12-14T10:00:01Z",
               message: { id: id, role: "assistant", content: [ block ] } }.merge(extra))
      end

      test "reads the conversation and skips the CLI's bookkeeping lines" do
        jsonl = line({ type: "file-history-snapshot", messageId: "x" }) +
                line({ type: "cost-state", totalCostUSD: 1 }) +
                user("Collect the tasks from the meeting notes") +
                assistant("m1", { type: "thinking", thinking: "hmm" }) +
                assistant("m1", { type: "text", text: "Reading the notes." }) +
                assistant("m1", { type: "text", text: "Found three." })

        entries = ClaudeCodeTranscript.parse(jsonl).entries

        assert_equal [ [ "message", "user", "Collect the tasks from the meeting notes" ], [ "thinking", nil, "hmm" ],
                       [ "message", "agent", "Reading the notes." ], [ "message", "agent", "Found three." ] ],
                     entries.map { |e| e.values_at(:type, :role, :text) }
      end

      test "pairs a tool call with its result" do
        jsonl = assistant("m1", { type: "tool_use", id: "t1", name: "Bash",
                                  input: { command: "ls -la", description: "List the files" } }) +
                assistant("m1", { type: "tool_use", id: "t2", name: "Read", input: { file_path: "/workspace/a.md" } }) +
                user([ { type: "tool_result", tool_use_id: "t1", content: "a.md\nb.md" } ]) +
                user([ { type: "tool_result", tool_use_id: "t2", is_error: true,
                         content: [ { type: "text", text: "File does not exist." } ] } ])

        bash, read = ClaudeCodeTranscript.parse(jsonl).entries

        assert_equal [ "command", "List the files", "ls -la", "done", "a.md\nb.md" ],
                     bash.values_at(:kind, :summary, :detail, :status, :output)
        assert_equal [ "read", "/workspace/a.md", "failed", "File does not exist." ],
                     read.values_at(:kind, :summary, :status, :output)
      end

      test "an edit and a new file come as a diff; a thought is kept, a redacted one is not" do
        jsonl = assistant("m1", { type: "thinking", thinking: "The list lives in notes.md" }) +
                assistant("m1", { type: "thinking", thinking: "", signature: "sig" }) +
                assistant("m1", { type: "tool_use", id: "t1", name: "Edit",
                                  input: { file_path: "/workspace/notes.md", old_string: "a\nb", new_string: "a\nc" } }) +
                assistant("m1", { type: "tool_use", id: "t2", name: "Write",
                                  input: { file_path: "/workspace/todo.md", content: "- one\n- two" } })

        thought, edit, write = ClaudeCodeTranscript.parse(jsonl).entries

        assert_equal [ "thinking", "The list lives in notes.md" ], thought.values_at(:type, :text)
        assert_equal [ "write", "/workspace/notes.md", "-a\n-b\n+a\n+c", nil ], edit.values_at(:kind, :summary, :diff, :detail)
        assert_equal "+- one\n+- two", write[:diff]
      end

      test "a call with no result yet is still running" do
        entries = ClaudeCodeTranscript.parse(
          assistant("m1", { type: "tool_use", id: "t1", name: "mcp__aixle-tools__finish_session", input: {} })
        ).entries

        assert_equal [ "other", "mcp__aixle-tools__finish_session", "running" ], entries.first.values_at(:kind, :name, :status)
      end

      test "the todo list becomes a plan" do
        entries = ClaudeCodeTranscript.parse(
          assistant("m1", { type: "tool_use", id: "t1", name: "TodoWrite",
                            input: { todos: [ { content: "Read notes", status: "completed" },
                                              { content: "Write summary", status: "in_progress" } ] } })
        ).entries

        assert_equal "plan", entries.first[:type]
        assert_equal [ { text: "Read notes", status: "completed" }, { text: "Write summary", status: "in_progress" } ],
                     entries.first[:items]
      end

      test "hides injected context, sub-agent lines and meta lines; names an interruption" do
        jsonl = user("<command-name>/clear</command-name>") +
                user("<system-reminder>ctx</system-reminder>") +
                user("Some meta", isMeta: true) +
                assistant("s1", { type: "text", text: "sub-agent talk" }, isSidechain: true) +
                user([ { type: "text", text: "[Request interrupted by user]" } ])

        entries = ClaudeCodeTranscript.parse(jsonl).entries

        assert_equal [ [ "notice", "Stopped by the person." ] ], entries.map { |e| e.values_at(:type, :text) }
      end

      test "ids come from the line alone, so a piece read twice gives the same entries" do
        line = assistant("m1", { type: "text", text: "Done." }, uuid: "u-7")

        first = ClaudeCodeTranscript.parse(user("hi") + line).entries.last
        again = ClaudeCodeTranscript.parse(line).entries.last

        assert_equal "u-7-0", first[:id]
        assert_equal first, again
      end

      test "a result whose call came in an earlier piece is an update of that call" do
        parsed = ClaudeCodeTranscript.parse(
          assistant("m1", { type: "tool_use", id: "t0", name: "ToolSearch", input: {} }) +
          user([ { type: "tool_result", tool_use_id: "t0", content: "hidden" } ]) +
          user([ { type: "tool_result", tool_use_id: "t1", is_error: true, content: "boom" } ])
        )

        assert_empty parsed.entries
        assert_equal [ { id: "t1", status: "failed", output: "boom" } ], parsed.updates
      end

      test "a line cut by a tail read or a half-written last line is skipped" do
        jsonl = "ssage\":{\"role\":\"user\"}}\n" + user("hello") + "{\"type\":\"assistant\",\"mess"

        entries = ClaudeCodeTranscript.parse(jsonl).entries

        assert_equal [ "hello" ], entries.map { |e| e[:text] }
      end

      test "what Aixle types into the prompt is a notice, not the person's words" do
        said = ->(text) { { type: "user", uuid: SecureRandom.uuid, timestamp: "2026-12-14T10:00:00Z", message: { content: text } }.to_json + "\n" }
        jsonl = said.(Sessions::Checks::TurnEnd::MESSAGE) +
                said.("#{Pages::Delivery::STARTED_PROMPT} New message on the page: /workspace/pages/p/messages/1.md") +
                said.("Fix the build")

        assert_equal [ [ "notice", "Aixle reminded the agent that this automatic session is not finished." ],
                       [ "notice", "A visitor wrote on the page." ], [ "message", "Fix the build" ] ],
                     ClaudeCodeTranscript.parse(jsonl).entries.map { |e| e.values_at(:type, :text) }
      end
    end
  end
end
