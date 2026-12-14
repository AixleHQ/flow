# frozen_string_literal: true

require "test_helper"

module Sessions
  module Chat
    class CopilotTranscriptTest < ActiveSupport::TestCase
      def event(type, data, id: SecureRandom.uuid)
        { id: id, timestamp: "2026-12-14T10:00:00.000Z", type: type, data: data }.to_json + "\n"
      end

      test "a reply carries its thinking and the calls it asked for, each settled by its result" do
        jsonl = event("user.message", { content: "Fix the build" }, id: "e1") +
                event("assistant.message", { messageId: "m1", content: "Running the tests.", reasoningText: "Start with make.",
                                             toolRequests: [ { toolCallId: "c1", name: "bash", arguments: { command: "make test", description: "Run the tests" } },
                                                             { toolCallId: "c2", name: "report_intent", arguments: { intent: "Testing" } },
                                                             { toolCallId: "c3", name: "edit", arguments: { path: "app/a.rb", old_str: "a", new_str: "b" } } ] }, id: "e2") +
                event("tool.execution_complete", { toolCallId: "c1", success: false, error: { message: "exit 2" } }) +
                event("tool.execution_complete", { toolCallId: "c2", success: true, result: { content: "ok" } }) +
                event("tool.execution_complete", { toolCallId: "c3", success: true, result: { content: "File updated" } })

        parsed = CopilotTranscript.parse(jsonl)

        assert_equal [ [ "message", "Fix the build" ], [ "thinking", "Start with make." ], [ "message", "Running the tests." ] ],
                     parsed.entries.first(3).map { |e| e.values_at(:type, :text) }
        bash, edit = parsed.entries.last(2)
        assert_equal [ "command", "Run the tests", "make test", "failed", "exit 2" ],
                     bash.values_at(:kind, :summary, :detail, :status, :output)
        assert_equal [ "write", "app/a.rb", "-a\n+b", "done" ], edit.values_at(:kind, :summary, :diff, :status)
        assert_empty parsed.updates
      end

      test "its todo table, written with sql, is the plan" do
        sql = ->(id, query) { { toolCallId: id, name: "sql", arguments: { description: "Todos", query: query } } }
        insert = "INSERT INTO todos (id, title, description, status) VALUES " \
                 "('read', 'Read the notes', 'Read notes.md', 'in_progress'), ('fix', 'Fix it''s bug', 'Edit count.py', 'pending');"
        jsonl = event("assistant.message", { messageId: "m1", content: "", toolRequests: [ sql.("s1", insert) ] }) +
                event("assistant.message", { messageId: "m2", content: "", toolRequests: [ sql.("s2", "UPDATE todos SET status = 'done' WHERE id = 'read';") ] }) +
                event("assistant.message", { messageId: "m3", content: "", toolRequests: [ sql.("s3", "SELECT * FROM todos;") ] }) +
                event("tool.execution_complete", { toolCallId: "s1", success: true, result: { content: "2 row(s) inserted." } }) +
                event("assistant.message", { messageId: "m4", content: "", toolRequests: [ sql.("q1", "SELECT count(*) FROM files;") ] })

        parsed = CopilotTranscript.parse(jsonl)

        first, second, other = parsed.entries
        assert_equal [ [ "Read the notes", "in_progress" ], [ "Fix it's bug", "pending" ] ], first[:items].map { |i| i.values_at(:text, :status) }
        assert_equal %w[completed pending], second[:items].map { |i| i[:status] }
        assert_equal [ "tool", "sql" ], other.values_at(:type, :name)
        assert_equal 3, parsed.entries.size
        assert_empty parsed.updates
      end

      test "a todo update with a condition beyond the id leaves the plan as it was" do
        insert = "INSERT INTO todos (id, title, status) VALUES ('read', 'Read the notes', 'pending');"
        update = "UPDATE todos SET status = 'done' WHERE id = 'read' AND status = 'blocked';"
        jsonl = event("assistant.message", { messageId: "m1", content: "",
                                             toolRequests: [ { toolCallId: "s1", name: "sql", arguments: { query: insert } },
                                                             { toolCallId: "s2", name: "sql", arguments: { query: update } } ] })

        assert_equal [ %w[pending] ], CopilotTranscript.parse(jsonl).entries.map { |e| e[:items].map { |i| i[:status] } }
      end

      test "a todo update without the rows it changes asks for a whole read" do
        jsonl = event("assistant.message", { messageId: "m1", content: "",
                                             toolRequests: [ { toolCallId: "s1", name: "sql", arguments: { query: "UPDATE todos SET status = 'done';" } } ] })

        assert CopilotTranscript.parse(jsonl).reread
      end

      test "a command that exits non-zero failed, and the shell's own trailer is left out" do
        jsonl = event("tool.execution_start", { toolCallId: "c1", toolName: "bash", arguments: { command: "python3 count.py" } }) +
                event("tool.execution_complete", { toolCallId: "c1", success: true, shellExecution: { exitCode: 1 },
                                                   result: { content: "NameError\n<shellId: 1 completed with exit code 1>" } })

        assert_equal [ "failed", "NameError" ], CopilotTranscript.parse(jsonl).entries.sole.values_at(:status, :output)
      end

      test "an MCP call is named by its server and tool, and a result from an earlier piece is an update" do
        jsonl = event("tool.execution_start", { toolCallId: "c9", toolName: "aixle-tools-finish_session",
                                                mcpServerName: "aixle-tools", mcpToolName: "finish_session", arguments: {} }) +
                event("tool.execution_complete", { toolCallId: "c0", success: true, result: { content: "done" } }) +
                event("abort", { reason: "user" })

        parsed = CopilotTranscript.parse(jsonl)

        assert_equal [ [ "tool", "mcp__aixle-tools__finish_session", nil ], [ "notice", nil, "Stopped by the person." ] ],
                     parsed.entries.map { |e| e.values_at(:type, :name, :text) }
        assert_equal [ { id: "c0", status: "done", output: "done" } ], parsed.updates
      end
    end
  end
end
