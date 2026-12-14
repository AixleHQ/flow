# frozen_string_literal: true

module Sessions
  module Chat
    # Codex's rollout (`~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<thread id>.jsonl`) as
    # chat entries.
    #
    # Every line is `{timestamp, type, payload}`. In the paginated history every rollout
    # has written since 0.17x, each finished step of a turn is one `event_msg`
    # `item_completed` whose `item` is the whole record: a command with its output, a
    # patch with its diff, an MCP call with its result. The `response_item` lines repeat
    # the same turn as the model saw it and are left alone, as are the large
    # `session_meta`, `world_state` and `turn_context` lines. A step still running is not
    # in the file yet: Codex writes an item once it is done.
    class CodexTranscript < Transcript
      FAILED = %w[failed declined interrupted].freeze
      RUNNING = %w[in_progress inProgress].freeze

      # What the CLI puts into the first user message of a thread besides the person's words.
      INJECTED_USER_TEXT = /\A\s*<(environment_context|user_instructions|user_shell_command|turn_aborted)>/

      def self.paths(home_dir) = [ "#{home_dir}/.codex/sessions/*/*/*/rollout-*.jsonl" ]

      def self.line_pattern = '"type":"(item_completed|task_complete|turn_aborted)"'

      def self.stored?(name) = name.to_s.match?(/\Arollout-.+\.jsonl\z/)

      private

      def read(record, _line)
        payload = record["payload"]
        return unless record["type"] == "event_msg" && payload.is_a?(Hash)

        at = record["timestamp"]
        case payload["type"]
        when "item_completed" then read_item(payload["item"], at) if payload["item"].is_a?(Hash)
        when "task_complete" then task_error(payload, at)
        when "turn_aborted" then aborted("#{payload['turn_id']}-aborted", payload["reason"], at)
        end
      end

      def read_item(item, at)
        id = item["id"]
        case item["type"]
        when "UserMessage" then user_message(item, at)
        when "AgentMessage" then message(id, "agent", text_of(item["content"]), at)
        when "Plan" then message(id, "agent", item["text"], at)
        when "Reasoning" then thinking(id, Array(item["summary_text"]).join("\n\n"), at)
        when "CommandExecution" then command(item, at)
        when "FileChange" then file_change(item, at)
        when "McpToolCall" then mcp_call(item, at)
        when "DynamicToolCall" then dynamic_call(item, at)
        when "WebSearch" then tool(id: id, kind: "web", name: "WebSearch", summary: item["query"], status: "done", at: at)
        when "ImageView" then tool(id: id, kind: "read", name: "ImageView", summary: item["path"], status: "done", at: at)
        when "CollabAgentToolCall" then helper(item, at)
        when "ContextCompaction" then summarized(id, at)
        end
      end

      def user_message(item, at)
        text = Array(item["content"]).filter_map { |part| part["text"] if part.is_a?(Hash) && part["type"] == "text" }.join("\n")
        return if text.match?(INJECTED_USER_TEXT)

        message(item["id"], "user", text, at)
      end

      # `parsed_cmd` is Codex's own reading of what a shell command does; a command that
      # only reads or searches is shown as that.
      def command(item, at)
        script = shell_script(item["command"])
        parsed = Array(item["parsed_cmd"]).select { |c| c.is_a?(Hash) }
        types = parsed.map { |c| c["type"] }.uniq
        kind, summary = if types == [ "read" ]
          [ "read", parsed.first["path"] || parsed.first["name"] ]
        elsif types.any? && (types - %w[search list_files]).empty?
          [ "search", parsed.first["query"] || parsed.first["path"] || parsed.first["cmd"] ]
        else
          [ "command", script ]
        end

        tool(id: item["id"], kind: kind, name: "shell", summary: summary, detail: script,
             status: state(item["status"], failed: item["exit_code"].to_i.nonzero?),
             output: item["aggregated_output"], at: at)
      end

      # `bash -lc "<script>"` is how Codex runs every command; the script is what was meant.
      def shell_script(argv)
        argv = Array(argv)
        return argv.last.to_s if argv.size == 3 && argv[1].to_s.match?(/\A-l?c\z/)

        argv.join(" ")
      end

      def file_change(item, at)
        changes = item["changes"].is_a?(Hash) ? item["changes"] : {}
        status = state(item["status"])
        changes.each_with_index do |(path, change), index|
          next unless change.is_a?(Hash)

          diff = case change["type"]
          when "add" then marked("+", change["content"])
          when "delete" then marked("-", change["content"])
          else unified(change["unified_diff"])
          end
          tool(id: "#{item['id']}-#{index}", kind: "write", name: change["type"] == "add" ? "create" : "apply_patch",
               summary: change["move_path"] || path, diff: diff, status: status,
               output: status == "failed" ? item["stderr"] : nil, at: at)
        end
      end

      def mcp_call(item, at)
        result = item["result"].is_a?(Hash) ? item["result"] : {}
        error = item.dig("error", "message")
        tool(id: item["id"], kind: "other", name: mcp(item["server"], item["tool"]), detail: pretty(item["arguments"]),
             status: state(item["status"], failed: error.present? || result["isError"]),
             output: error.presence || text_of(result["content"]), at: at)
      end

      def dynamic_call(item, at)
        name = [ item["namespace"], item["tool"] ].compact_blank.join("__")
        tool(id: item["id"], kind: "other", name: name, detail: pretty(item["arguments"]),
             status: state(item["status"], failed: item["success"] == false),
             output: item["error"].presence || text_of(item["content_items"]), at: at)
      end

      # Only starting a helper is something a person would follow; waiting on one,
      # messaging it and closing it are the CLI managing its threads.
      def helper(item, at)
        return unless item["tool"] == "spawn_agent"

        tool(id: item["id"], kind: "agent", name: "spawn_agent", summary: item["prompt"], detail: item["prompt"],
             status: state(item["status"]), at: at)
      end

      def state(status, failed: false)
        return "running" if RUNNING.include?(status)

        failed || FAILED.include?(status) ? "failed" : "done"
      end

      def task_error(payload, at)
        message = payload.dig("error", "message")
        notice("#{payload['turn_id']}-error", message, at) if message.present?
      end

      def aborted(id, reason, at)
        reason.to_s == "interrupted" ? stopped(id, at) : notice(id, "The turn was stopped.", at)
      end
    end
  end
end
