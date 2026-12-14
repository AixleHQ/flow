# frozen_string_literal: true

module Sessions
  module Chat
    # OpenCode's conversation as chat entries. OpenCode keeps it in its SQLite database, next
    # to the credentials, so the container's sync sidecar (docker/opencode/aixle-opencode-sync.py)
    # appends it to `~/.aixle/opencode-chat.jsonl`, one line per row of `session_message` and
    # `session_part`:
    #
    #   {"message": {id, session, type: user|assistant|idle, seq, data}, "updated": …}
    #   {"part": {message, ordinal, session, type: text|reasoning|tool, data}, "updated": …}
    #
    # A row is written again each time OpenCode updates it (a reply as it streams, a call as
    # it settles), so the last copy of an id is the current one. A user message holds its
    # text; an assistant message holds nothing to show and its parts hold the reply, the
    # thinking and the calls. A reply's text has no time of its own; it takes its message's,
    # when the message came in the same piece.
    class OpencodeTranscript < Transcript
      PATH = ".aixle/opencode-chat.jsonl"

      KINDS = {
        "shell" => "command", "bash" => "command",
        "read" => "read", "list" => "read",
        "grep" => "search", "glob" => "search", "codesearch" => "search",
        "write" => "write", "edit" => "write", "apply_patch" => "write", "patch" => "write",
        "webfetch" => "web", "websearch" => "web",
        "task" => "agent"
      }.freeze

      PLAN_TOOLS = %w[todowrite].freeze

      STOPPED = %w[aborted cancelled interrupted].freeze

      def self.paths(home_dir) = [ "#{home_dir}/#{PATH}" ]

      def self.line_pattern = '^\{"(message|part)":'

      def self.stored?(name) = name.to_s == File.basename(PATH)

      private

      def reset
        @times = {}
      end

      def read(record, _line)
        if record["message"].is_a?(Hash)
          read_message(record["message"])
        elsif record["part"].is_a?(Hash)
          read_part(record["part"])
        end
      end

      def read_message(row)
        data = row["data"].is_a?(Hash) ? row["data"] : {}
        id = row["id"].to_s
        at = @times[id] = time(data.dig("time", "created"))
        case row["type"]
        when "user" then message(id, "user", data["text"], at)
        when "assistant"
          error = data["error"]
          notice("#{id}-error", error.is_a?(Hash) ? error["message"] || error["name"] : error, at) if error.present?
        when "idle" then idle(id, data, at)
        end
      end

      def idle(id, data, at)
        outcome = data["outcome"].to_s
        return if outcome.blank? || outcome == "succeeded"

        STOPPED.include?(outcome) ? stopped(id, at) : notice(id, "The turn ended with #{outcome}.", at)
      end

      def read_part(row)
        data = row["data"].is_a?(Hash) ? row["data"] : {}
        id = "#{row['message']}-#{row['ordinal']}"
        at = time(data.dig("time", "created")) || @times[row["message"].to_s]
        case row["type"]
        when "text" then message(id, "agent", data["text"], at)
        when "reasoning" then thinking(id, data["text"], at)
        when "tool" then tool_part(id, data, at)
        end
      end

      def tool_part(id, data, at)
        name = data["name"].to_s
        state = data["state"].is_a?(Hash) ? data["state"] : {}
        input = state["input"].is_a?(Hash) ? state["input"] : {}
        return plan(id, todos(input["todos"]), at) if PLAN_TOOLS.include?(name)

        kind = KINDS.fetch(name, "other")
        tool(id: id, kind: kind, name: name, at: at,
             summary: summary(kind, input),
             detail: call_detail(kind, input, command: input["command"]),
             diff: diff(name, input, state["metadata"]), status: status(state), output: output(state))
      end

      def summary(kind, input)
        case kind
        when "command" then input["description"].presence || input["command"]
        when "search" then input["pattern"] || input["query"]
        when "web" then input["url"] || input["query"]
        when "agent" then input["description"] || input["prompt"]
        else input["path"] || input["filePath"]
        end
      end

      def diff(name, input, metadata)
        case name
        when "edit" then replacement(input["oldString"], input["newString"])
        when "write" then marked("+", input["content"])
        else
          files = metadata.is_a?(Hash) ? Array(metadata["files"]) : []
          files.filter_map { |file| unified(file["patch"]) if file.is_a?(Hash) }.join("\n").presence
        end
      end

      def status(state)
        exit_code = state.dig("metadata", "exit")
        return "failed" if exit_code.is_a?(Integer) && exit_code.nonzero?

        call_status(state["status"], done: %w[completed], failed: %w[error])
      end

      def output(state)
        error = state["error"]
        return error.is_a?(Hash) ? error["message"] : error.to_s if error.present?

        Array(state["content"]).filter_map { |part| part["text"] if part.is_a?(Hash) && part["type"] == "text" }.join("\n")
      end

      def time(millis) = millis.is_a?(Numeric) ? Time.at(millis / 1000.0).utc.iso8601(3) : nil
    end
  end
end
