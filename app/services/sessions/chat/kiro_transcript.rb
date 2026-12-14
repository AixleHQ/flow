# frozen_string_literal: true

module Sessions
  module Chat
    # Kiro's v3 session record (`~/.kiro/sessions/<workspace>/sess_<id>/messages.jsonl`) as
    # chat entries.
    #
    # Every line is `{id, timestamp, payload: {type, …}}`. A tool call is written once, as
    # it starts (`status: pending`); its result comes on a `tool_result` line naming the
    # same `toolCallId`, which also carries Kiro's own category (`kind`) and a title the
    # model wrote for a person ("Run count.py script"). A call may be written again as it
    # settles, under the same id. `session_start` holds the whole context the agent starts
    # with, and the usage and hook lines are bookkeeping: the line filter leaves them out.
    #
    # A helper's own steps go to `sub-executions/<id>.jsonl`; here a helper is one step,
    # from `sub_agent_start` to `sub_agent_complete`.
    class KiroTranscript < Transcript
      KINDS = {
        "execute_bash" => "command", "execute_shell" => "command", "execute_cmd" => "command",
        "read_file" => "read", "read_files" => "read", "fs_read" => "read", "list_directory" => "read",
        "str_replace" => "write", "fs_write" => "write", "write_file" => "write", "create_file" => "write",
        "delete_file" => "write", "move_file" => "write",
        "grep" => "search", "glob" => "search", "grep_search" => "search", "file_search" => "search",
        "web_fetch" => "web", "web_search" => "web",
        "use_subagent" => "agent", "invoke_sub_agent" => "agent"
      }.freeze

      # Kiro's own categories, on a tool's result: what a tool it has no entry for above is.
      CATEGORIES = {
        "execute" => "command", "read" => "read", "edit" => "write", "delete" => "write", "move" => "write",
        "search" => "search", "fetch" => "web"
      }.freeze

      STOPPED = %w[cancelled canceled interrupted user_cancelled].freeze
      DONE = %w[completed success].freeze
      FAILED = %w[failed error rejected].freeze

      def self.paths(home_dir) = [ "#{home_dir}/.kiro/sessions/*/sess_*/messages.jsonl" ]

      def self.line_pattern
        '"type":"(user|assistant|tool_call|tool_result|sub_agent_start|sub_agent_complete|turn_end|session_metadata)"'
      end

      def self.stored?(name) = name.to_s.match?(/\Asess_[^\/]+\.messages\.jsonl\z/)

      private

      def read(record, _line)
        payload = record["payload"]
        return unless payload.is_a?(Hash)

        id = record["id"]
        at = record["timestamp"]
        case payload["type"]
        when "user" then message(id, "user", payload["content"], at)
        when "assistant" then assistant(id, payload, at)
        when "tool_call" then tool_call(payload, at)
        when "tool_result" then tool_result(payload)
        when "sub_agent_start" then helper(payload, at)
        when "sub_agent_complete"
          finish(payload["subSessionId"], failed: payload["status"] == "error",
                                          output: payload["errorMessage"].presence || payload["response"])
        when "turn_end" then turn_end(id, payload, at)
        when "session_metadata" then display_error(id, payload, at)
        end
      end

      def assistant(id, payload, at)
        case payload["operationType"]
        when "Reasoning" then thinking(id, payload["content"], at)
        when "Summary" then summarized(id, at)
        else message(id, "agent", payload["content"], at)
        end
      end

      # The row that settles a call may come after its result; what the result said stays.
      def tool_call(payload, at)
        args = payload["args"].is_a?(Hash) ? payload["args"] : {}
        name = payload["toolName"].to_s
        kind = KINDS[name] || CATEGORIES.fetch(payload["kind"].to_s, "other")
        previous = entry(payload["toolCallId"].to_s)
        call = tool(id: payload["toolCallId"], kind: kind, name: name, at: at,
                    summary: summary(kind, args) || payload["title"],
                    detail: call_detail(kind, args.except("toolName"), command: args["command"],
                                                                       prompt: args["prompt"] || args["task"]),
                    diff: diff(name, args), status: call_status(payload["status"], done: DONE, failed: FAILED))
        return unless previous&.dig(:output) || previous&.dig(:status) == "failed"

        call[:output] ||= previous[:output]
        call[:status] = "failed" if previous[:status] == "failed"
      end

      # A result names its tool's category, which a tool missing from KINDS lacks until then.
      def tool_result(payload)
        call = entry(payload["toolCallId"].to_s)
        call[:kind] = CATEGORIES.fetch(payload["kind"].to_s, "other") if call && call[:type] == "tool" && call[:kind] == "other"
        finish(payload["toolCallId"], failed: payload["success"] == false, output: text_of(payload["content"]))
      end

      def summary(kind, args)
        case kind
        when "command" then args["description"].presence || args["command"]
        when "search" then args["pattern"] || args["query"]
        when "web" then args["url"] || args["query"]
        when "agent" then args["description"] || args["task"] || args["prompt"]
        else args["path"] || args["file_path"]
        end
      end

      def helper(payload, at)
        tool(id: payload["subSessionId"], kind: "agent", name: payload["subAgentName"] || "sub_agent", at: at,
             summary: payload["explanation"].presence || payload["subAgentName"], detail: payload["prompt"])
      end

      def diff(name, args)
        return replacement(args["oldStr"], args["newStr"]) if name == "str_replace"

        marked("+", args["text"] || args["content"]) if name.in?(%w[fs_write write_file create_file])
      end

      def turn_end(id, payload, at)
        reason = payload["stopReason"].to_s
        stopped(id, at) if STOPPED.include?(reason)
      end

      def display_error(id, payload, at)
        return unless payload["key"] == "displayError"

        value = payload["value"]
        failure(id, value.is_a?(Hash) ? value["message"] : value, at)
      end
    end
  end
end
