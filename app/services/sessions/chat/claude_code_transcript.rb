# frozen_string_literal: true

module Sessions
  module Chat
    # Claude Code's transcript (`~/.claude/projects/<escaped cwd>/<session id>.jsonl`) as
    # chat entries.
    #
    # One JSON object per line. Only `user` and `assistant` lines carry the conversation;
    # every other type (attachments, cost state, request bookkeeping — new ones arrive
    # with most releases) is skipped. An assistant message is spread over several lines
    # that share `message.id`, one content block each. A tool's result comes back on a
    # `user` line as a `tool_result` block naming the `tool_use` it answers.
    class ClaudeCodeTranscript < Transcript
      KINDS = {
        "Bash" => "command", "BashOutput" => "command", "KillShell" => "command", "PowerShell" => "command",
        "Write" => "write", "Edit" => "write", "MultiEdit" => "write", "NotebookEdit" => "write",
        "Read" => "read", "NotebookRead" => "read", "LS" => "read",
        "Grep" => "search", "Glob" => "search",
        "WebFetch" => "web", "WebSearch" => "web",
        "Task" => "agent", "Agent" => "agent"
      }.freeze

      # Bookkeeping the CLI does for itself; a person has nothing to read in it.
      HIDDEN_TOOLS = %w[ToolSearch].freeze

      PLAN_TOOL = "TodoWrite"

      # The CLI's own wrappers around slash commands and injected context.
      HIDDEN_USER_TEXT = /\A\s*<(command-name|command-message|command-args|local-command-stdout|local-command-caveat|system-reminder)>/

      INTERRUPTED = /\A\[Request interrupted by user/

      def self.paths(home_dir) = [ "#{home_dir}/.claude/projects/*/*.jsonl" ]

      # Of the transcript's line types only these two are the conversation; the others
      # (request blobs, prompt snapshots) are most of the file's bytes — 2.3 of 3.5 MB in
      # an hour-long session — and would push the first message out of a tail read.
      def self.line_pattern = '"type":"(user|assistant)"'

      def self.stored?(name) = name.to_s.end_with?(".jsonl")

      private

      def read(record, _line)
        return if record["isSidechain"] || record["isMeta"]

        case record["type"]
        when "user" then read_user(record)
        when "assistant" then read_assistant(record)
        end
      end

      def read_user(record)
        content = record.dig("message", "content")
        at = record["timestamp"]
        if record["isCompactSummary"]
          return summarized(record["uuid"], at)
        end

        blocks = content.is_a?(String) ? [ { "type" => "text", "text" => content } ] : Array(content)
        blocks.each_with_index do |block, index|
          next unless block.is_a?(Hash)

          case block["type"]
          when "text" then user_text(block["text"].to_s, "#{record['uuid']}-#{index}", at)
          when "tool_result" then finish(block["tool_use_id"], failed: block["is_error"], output: text_of(block["content"]))
          end
        end
      end

      def user_text(text, id, at)
        return if text.match?(HIDDEN_USER_TEXT)
        return stopped(id, at) if text.match?(INTERRUPTED)

        message(id, "user", text, at)
      end

      def read_assistant(record)
        content = Array(record.dig("message", "content"))
        at = record["timestamp"]
        if record["isApiErrorMessage"]
          return notice(record["uuid"], text_of(content).presence || "The model returned an error.", at)
        end

        content.each_with_index do |block, index|
          next unless block.is_a?(Hash)

          id = "#{record['uuid']}-#{index}"
          case block["type"]
          when "text" then message(id, "agent", block["text"], at)
          when "thinking" then thinking(id, block["thinking"], at)
          when "tool_use" then tool_use(block, at)
          end
        end
      end

      def tool_use(block, at)
        name = block["name"].to_s
        input = block["input"].is_a?(Hash) ? block["input"] : {}
        return hide(block["id"]) if HIDDEN_TOOLS.include?(name)
        return plan(block["id"], todos(input["todos"]), at) if name == PLAN_TOOL

        kind = KINDS.fetch(name, "other")
        tool(id: block["id"], kind: kind, name: name, at: at, summary: summary(name, input),
             detail: call_detail(kind, input, command: input["command"], prompt: input["prompt"]),
             diff: diff(name, input))
      end

      def summary(name, input)
        case name
        when "Bash", "PowerShell" then input["description"].presence || input["command"]
        when "Grep", "Glob" then input["pattern"]
        when "WebFetch" then input["url"]
        when "WebSearch" then input["query"]
        when "Task", "Agent" then input["description"]
        else input["file_path"] || input["notebook_path"] || input["path"]
        end
      end

      def diff(name, input)
        case name
        when "Write" then marked("+", input["content"])
        when "Edit" then replacement(input["old_string"], input["new_string"])
        when "MultiEdit"
          Array(input["edits"]).filter_map { |e| replacement(e["old_string"], e["new_string"]) if e.is_a?(Hash) }.join("\n")
        end
      end
    end
  end
end
