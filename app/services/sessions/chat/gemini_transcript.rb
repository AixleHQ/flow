# frozen_string_literal: true

module Sessions
  module Chat
    # Gemini CLI's chat record (`~/.gemini/tmp/<project>/chats/session-<time>-<id>.jsonl`) as
    # chat entries.
    #
    # Lines are messages, `{id, timestamp, type, content, …}`, but the file is not a log:
    # a message is written again under the same id each time its tool calls or tokens
    # change (the last copy is the message), `{"$rewindTo": id}` takes back that message
    # and everything after it, and `{"$set": {"messages": […]}}` replaces the whole list.
    # Either of the last two means a reader holding an earlier piece must start over.
    #
    # One `gemini` message carries the model's text, its thoughts and its tool calls with
    # their results. A write's result display is a FileDiff with a unified diff.
    class GeminiTranscript < Transcript
      KINDS = {
        "run_shell_command" => "command",
        "read_file" => "read", "read_many_files" => "read", "list_directory" => "read",
        "glob" => "search", "grep_search" => "search", "search_file_content" => "search",
        "write_file" => "write", "replace" => "write", "edit" => "write",
        "google_web_search" => "web", "web_fetch" => "web",
        "invoke_agent" => "agent", "delegate_to_agent" => "agent"
      }.freeze

      PLAN_TOOL = "write_todos"

      DONE = %w[success].freeze
      FAILED = %w[error cancelled].freeze

      # Gemini CLI 0.60 opens a chat with its own setup (date, OS, workspace tree) written
      # as the person's first message.
      CONTEXT = /\A\s*<session_context>/

      def self.paths(home_dir) = [ "#{home_dir}/.gemini/tmp/*/chats/session-*.jsonl" ]

      def self.line_pattern = '"type":"(user|gemini|error|warning)"|"\$rewindTo"|"\$set":\{"messages"'

      def self.stored?(name) = name.to_s.match?(/\Asession-.+\.jsonl\z/)

      private

      def read(record, _line)
        if record.key?("$rewindTo")
          rewind_to(record["$rewindTo"])
        elsif record["$set"].is_a?(Hash) && record["$set"]["messages"].is_a?(Array)
          reread!
          drop_from(0)
          record["$set"]["messages"].each { |m| read_message(m) if m.is_a?(Hash) }
        else
          read_message(record)
        end
      end

      def read_message(record)
        id = record["id"]
        return if id.blank?

        started(id)
        at = record["timestamp"]
        case record["type"]
        when "user"
          text = text_of(record["displayContent"] || record["content"])
          message(id, "user", text, at) unless text.match?(CONTEXT)
        when "gemini" then reply(id, record, at)
        when "error", "warning" then notice(id, text_of(record["content"]), at)
        end
      end

      def reply(id, record, at)
        thoughts = Array(record["thoughts"]).filter_map do |t|
          next unless t.is_a?(Hash)

          [ t["subject"].presence && "**#{t['subject']}**", t["description"] ].compact_blank.join("\n")
        end
        thinking("#{id}-thought", thoughts.join("\n\n"), at)
        message(id, "agent", text_of(record["content"]), at)
        Array(record["toolCalls"]).each { |call| tool_call(call, at) if call.is_a?(Hash) }
      end

      def tool_call(call, at)
        name = call["name"].to_s
        args = call["args"].is_a?(Hash) ? call["args"] : {}
        at = call["timestamp"] || at
        return plan(call["id"], todos(args["todos"], text: "description"), at) if name == PLAN_TOOL

        kind = KINDS.fetch(name, "other")
        tool(id: call["id"], kind: kind, name: flat_mcp(name), at: at,
             summary: summary(kind, args) || call["description"],
             detail: call_detail(kind, args, command: args["command"], prompt: args["prompt"] || args["task"]),
             diff: diff(name, args, call["resultDisplay"]),
             status: call_status(call["status"], done: DONE, failed: FAILED), output: output(call))
      end

      def summary(kind, args)
        case kind
        when "command" then args["description"].presence || args["command"]
        when "search" then args["pattern"]
        when "web" then args["url"] || args["query"] || args["prompt"]
        when "agent" then args["description"] || args["task"] || args["prompt"]
        else args["file_path"] || args["dir_path"] || args["path"]
        end
      end

      def diff(name, args, display)
        return unified(display["fileDiff"]) if display.is_a?(Hash) && display["fileDiff"].present?

        case name
        when "write_file" then marked("+", args["content"])
        when "replace", "edit" then replacement(args["old_string"], args["new_string"])
        end
      end

      def output(call)
        display = call["resultDisplay"]
        return display if display.is_a?(String)

        Array(call["result"]).filter_map do |part|
          response = part.is_a?(Hash) && part.dig("functionResponse", "response")
          next unless response.is_a?(Hash)

          response["output"] || response["error"] || response["llmContent"]
        end.join("\n")
      end

      def rewind_to(id)
        reread!
        start = @starts.delete(id.to_s)
        drop_from(start) if start
      end
    end
  end
end
