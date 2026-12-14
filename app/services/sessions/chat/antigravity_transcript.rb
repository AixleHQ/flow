# frozen_string_literal: true

module Sessions
  module Chat
    # Antigravity's compact transcript
    # (`~/.gemini/antigravity-cli/brain/<conversation>/.system_generated/logs/transcript.jsonl`)
    # as chat entries.
    #
    # Every line is one step: `{step_index, source, type, status, created_at, content, …}`.
    # A `PLANNER_RESPONSE` step is one model turn — its text, its thinking and the tool
    # calls it asks for — and the steps after it answer those calls in order, with no id
    # linking them. So a call is named after the step expected to answer it (the planner's
    # index plus its place in the list), and a result read in a later piece than its call
    # still finds it. This is the compact file: a long field can be cut short, and the
    # full text in the sibling `transcript_full.jsonl` is not read.
    #
    # An error (a model out of capacity, a failed retry) is a `SYSTEM` step whose text is in
    # `error`. An MCP call is `call_mcp_tool`, naming its `ServerName` and `ToolName`.
    #
    # Arguments are PascalCase and encoded twice (`"Path":"\"a.rb\""`). A result starts
    # with the CLI's own `Created At:` / `Completed At:` lines, and a command's says how it
    # exited in its text. The tool names changed over 1.5.x (`view_file` became
    # `read_file`); both sets are read.
    class AntigravityTranscript < Transcript
      KINDS = {
        "run_command" => "command", "send_command_input" => "command", "command_status" => "command",
        "read_file" => "read", "view_file" => "read", "view_file_outline" => "read", "view_code_item" => "read",
        "list_dir" => "read", "list_directory" => "read",
        "grep_search" => "search", "find_by_name" => "search", "codebase_search" => "search", "search_files" => "search",
        "write_file" => "write", "edit_file" => "write",
        "write_to_file" => "write", "replace_file_content" => "write", "multi_replace_file_content" => "write",
        "search_web" => "web", "read_url_content" => "web",
        "invoke_subagent" => "agent"
      }.freeze

      # Steps the agent takes to manage its own work.
      HIDDEN_TOOLS = %w[task_boundary].freeze

      PLAN_TOOL = "update_steps"
      MCP_TOOL = "call_mcp_tool"

      RESULT_HEADER = /\A(?:(?:Created|Completed) At: [^\n]*\n)+/
      EXIT_CODE = /\ACommand exited with code (-?\d+)\.\s*/
      COMMAND_OUTPUT = /\ACommand output:\n/

      PATH_ARGS = %w[Path TargetFile AbsolutePath DirectoryPath SearchPath SearchDirectory File].freeze
      QUERY_ARGS = %w[Query Pattern Url SearchQuery].freeze

      def self.paths(home_dir) = [ "#{home_dir}/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl" ]

      def self.line_pattern = '"source":"(USER_EXPLICIT|USER_IMPLICIT|MODEL)"|"type":"ERROR_MESSAGE"'

      def self.stored?(name) = name.to_s.end_with?(".transcript.jsonl")

      private

      def reset
        @pending = []
      end

      def read(record, _line)
        index = record["step_index"]
        return if index.nil?

        at = record["created_at"]
        case record["type"]
        when "USER_INPUT" then message("step-#{index}", "user", request(record["content"]), at)
        when "PLANNER_RESPONSE" then planner(record, index, at)
        when "ERROR_MESSAGE" then failure("step-#{index}", record["error"].presence || record["content"], at)
        else result(record, index) if record["source"] == "MODEL"
        end
      end

      # The CLI wraps what the person typed in tags of its own and adds context after it.
      def request(content)
        content.to_s[%r{<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>}m, 1] || content.to_s
      end

      def planner(record, index, at)
        thinking("step-#{index}-thought", record["thinking"], at)
        message("step-#{index}", "agent", record["content"], at)
        Array(record["tool_calls"]).each_with_index do |call, position|
          next unless call.is_a?(Hash)

          id = "step-#{index + 1 + position}"
          @pending << id
          tool_call(id, call["name"].to_s, call["args"].is_a?(Hash) ? call["args"] : {}, at)
        end
      end

      def tool_call(id, name, args, at)
        return hide(id) if HIDDEN_TOOLS.include?(name)
        return steps(id, arg(args, "steps"), at) if name == PLAN_TOOL
        return mcp_call(id, args, at) if name == MCP_TOOL

        kind = KINDS.fetch(name, "other")
        tool(id: id, kind: kind, name: flat_mcp(name), at: at, summary: summary(kind, args),
             detail: call_detail(kind, args.except("toolAction", "toolSummary"),
                                 command: arg(args, "CommandLine"), prompt: arg(args, "Prompt") || arg(args, "Task")),
             diff: diff(name, args))
      end

      def mcp_call(id, args, at)
        tool(id: id, kind: "other", name: mcp(arg(args, "ServerName"), arg(args, "ToolName")), at: at,
             detail: pretty(arg(args, "Arguments")))
      end

      def steps(id, list, at)
        hide(id)
        plan(id, todos(Array(list), text: "title"), at)
      end

      def result(record, index)
        id = @pending.shift || "step-#{index}"
        output = record["content"].to_s.sub(RESULT_HEADER, "").delete("\r")
        code = output[EXIT_CODE, 1]
        output = output.sub(EXIT_CODE, "").sub(COMMAND_OUTPUT, "")
        failed = record["status"] == "ERROR" || record["exit_code"].to_i.nonzero? || code.to_i.nonzero?
        finish(id, failed: failed, output: output)
      end

      def summary(kind, args)
        case kind
        when "command" then arg(args, "toolSummary").presence || arg(args, "CommandLine")
        when "search", "web" then QUERY_ARGS.lazy.filter_map { |key| arg(args, key) }.first
        end || PATH_ARGS.lazy.filter_map { |key| arg(args, key) }.first
      end

      def diff(name, args)
        case name
        when "write_to_file" then marked("+", arg(args, "CodeContent"))
        when "write_file" then marked("+", arg(args, "Content"))
        when "edit_file" then replacement(arg(args, "Target"), arg(args, "Replacement"))
        when "replace_file_content" then replacement(arg(args, "TargetContent"), arg(args, "ReplacementContent"))
        when "multi_replace_file_content"
          chunks = arg(args, "ReplacementChunks")
          Array(chunks).filter_map do |chunk|
            replacement(chunk["TargetContent"], chunk["ReplacementContent"]) if chunk.is_a?(Hash)
          end.join("\n")
        end
      end

      def arg(args, key)
        value = args[key]
        return value unless value.is_a?(String) && value.start_with?('"', "[", "{")

        JSON.parse(value)
      rescue JSON::ParserError
        value
      end
    end
  end
end
