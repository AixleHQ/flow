# frozen_string_literal: true

require "test_helper"

module Sessions
  module Chat
    class AntigravityTranscriptTest < ActiveSupport::TestCase
      FIXTURE = Rails.root.join("test/fixtures/files/antigravity/transcript.jsonl")

      test "reads a recorded session: the request, the planner's thinking and call, the call's result, the answer" do
        entries = AntigravityTranscript.parse(File.read(FIXTURE)).entries

        assert_equal [ [ "message", "user", "Run `sleep 6; echo hi`, then reply DONE." ],
                       [ "thinking", nil, "The user wants a shell command run." ],
                       [ "tool", nil, "sleep 6; echo hi" ],
                       [ "message", "agent", "DONE" ] ],
                     entries.map { |e| [ e[:type], e[:role], e[:text] || e[:summary] ] }
        assert_equal [ "step-2", "command", "done", "hi" ], entries[2].values_at(:id, :kind, :status, :output)
      end

      test "a result read in a later piece than its call still finds the call" do
        lines = File.readlines(FIXTURE)

        assert_equal "running", AntigravityTranscript.parse(lines[0..1].join).entries.last[:status]
        assert_equal [ { id: "step-2", status: "done", output: "hi" } ], AntigravityTranscript.parse(lines[2..].join).updates
      end

      test "an MCP call names its server and tool, and the CLI's own error is shown" do
        lines = [
          { step_index: 1, source: "MODEL", type: "PLANNER_RESPONSE", status: "DONE",
            tool_calls: [ { name: "call_mcp_tool", args: { ServerName: "\"aixle-tools\"", ToolName: "\"page_reply\"",
                                                           Arguments: "{\"text\":\"Hi\"}" } } ] },
          { step_index: 3, source: "SYSTEM", type: "ERROR_MESSAGE", status: "DONE",
            error: "API error (attempt 1): UNAVAILABLE (code 503): No capacity available" }
        ].map { |record| record.to_json + "\n" }

        assert(lines.all? { |line| line.match?(Regexp.new(AntigravityTranscript.line_pattern)) })
        call, error = AntigravityTranscript.parse(lines.join).entries
        assert_equal [ "mcp__aixle-tools__page_reply", "other", "{\n  \"text\": \"Hi\"\n}" ], call.values_at(:name, :kind, :detail)
        assert_equal [ "notice", "API error (attempt 1): UNAVAILABLE (code 503): No capacity available" ], error.values_at(:type, :text)
      end

      test "the person's words come out of the CLI's wrapper, and twice-encoded arguments are read" do
        jsonl = { step_index: 0, source: "USER_EXPLICIT", type: "USER_INPUT", status: "DONE",
                  content: "<USER_REQUEST>\nFix the build\n</USER_REQUEST>\n<ADDITIONAL_METADATA>cwd</ADDITIONAL_METADATA>" }.to_json + "\n" +
                { step_index: 1, source: "MODEL", type: "PLANNER_RESPONSE", status: "DONE",
                  tool_calls: [ { name: "replace_file_content",
                                  args: { TargetFile: "\"app/a.rb\"", TargetContent: "a", ReplacementContent: "b" } } ] }.to_json + "\n" +
                { step_index: 2, source: "MODEL", type: "CODE_ACTION", status: "ERROR", content: "no match" }.to_json + "\n"

        request, edit = AntigravityTranscript.parse(jsonl).entries

        assert_equal "Fix the build", request[:text]
        assert_equal [ "write", "app/a.rb", "-a\n+b", "failed" ], edit.values_at(:kind, :summary, :diff, :status)
      end

      test "a 1.5.30 session: its steps are the plan, a command fails by its exit code, the CLI's timestamps are left out" do
        steps = ->(*statuses) { statuses.each_with_index.map { |status, i| { status: status, title: "Step #{i + 1}" } }.to_json }
        line = ->(record) { record.to_json + "\n" }
        jsonl = line.({ step_index: 0, source: "USER_EXPLICIT", type: "USER_INPUT", status: "DONE", content: "<USER_REQUEST>\nFix count.py\n</USER_REQUEST>" }) +
                line.({ step_index: 1, source: "MODEL", type: "PLANNER_RESPONSE", status: "DONE",
                        tool_calls: [ { name: "update_steps", args: { steps: steps.("in_progress", "pending") } },
                                      { name: "run_command", args: { CommandLine: "\"python3 count.py\"", toolSummary: "\"Run count.py\"" } } ] }) +
                line.({ step_index: 2, source: "MODEL", type: "GENERIC", status: "DONE", content: "Created At: x\nCompleted At: y\nOK" }) +
                line.({ step_index: 3, source: "MODEL", type: "GENERIC", status: "DONE", exit_code: 1,
                        content: "Created At: x\nCompleted At: y\nCommand exited with code 1.\n\nCommand output:\nNameError\r\n" }) +
                line.({ step_index: 4, source: "MODEL", type: "PLANNER_RESPONSE", status: "DONE",
                        tool_calls: [ { name: "update_steps", args: { steps: steps.("done", "in_progress") } },
                                      { name: "edit_file", args: { Path: "\"count.py\"", Target: "\"count_todo(\"", Replacement: "\"count_todos(\"" } },
                                      { name: "write_file", args: { Path: "\"summary.md\"", Content: "\"- Ana\\n\"" } } ] })

        entries = AntigravityTranscript.parse(jsonl).entries

        assert_equal %w[message plan tool plan tool tool], entries.map { |e| e[:type] }
        assert_equal [ [ "Step 1", "in_progress" ], [ "Step 2", "pending" ] ], entries[1][:items].map { |i| i.values_at(:text, :status) }
        assert_equal [ "command", "Run count.py", "python3 count.py", "failed", "NameError\n" ],
                     entries[2].values_at(:kind, :summary, :detail, :status, :output)
        assert_equal %w[completed in_progress], entries[3][:items].map { |i| i[:status] }
        assert_equal [ "write", "count.py", "-count_todo(\n+count_todos(" ], entries[4].values_at(:kind, :summary, :diff)
        assert_equal [ "write", "+- Ana" ], entries[5].values_at(:kind, :diff)
      end
    end
  end
end
