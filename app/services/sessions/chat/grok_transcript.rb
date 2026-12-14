# frozen_string_literal: true

require "digest"

module Sessions
  module Chat
    # Grok Build's session updates (`~/.grok/sessions/<escaped cwd>/<id>/updates.jsonl`) as
    # chat entries.
    #
    # Every line is one ACP `session/update` notification, `{timestamp (unix seconds),
    # params: {update: {sessionUpdate, …}}}`. Text comes as chunks — of the person's
    # message, of the agent's reply, of its thinking — with no id. Consecutive chunks of
    # one kind are joined here, and each entry made of them is marked `chunk`, so that the
    # chat also joins the ones a piece boundary split. An entry's id is the digest of where
    # the piece starts and of its first line: the timestamp is whole seconds, so one short
    # chunk ("the") recurs within a second, and a line's own digest would name an entry an
    # earlier piece already named.
    #
    # A call starts as `tool_call`, named and typed by the CLI itself in `_meta["x.ai/tool"]`
    # (`kind`: read, execute, write, …); the `tool_call_update`s with its `toolCallId` add
    # ACP's own `kind`, then its status and output. An MCP tool is called through `use_tool`
    # (`tool_name` "<server>__<tool>", `tool_input`), after `search_tool` looked it up.
    # `turn_completed` says how a turn ended.
    class GrokTranscript < Transcript
      KINDS = {
        "execute" => "command", "read" => "read", "write" => "write", "edit" => "write", "delete" => "write",
        "move" => "write", "search" => "search", "fetch" => "web"
      }.freeze

      # Looking up an MCP tool before calling it: bookkeeping, not work.
      HIDDEN_TOOLS = %w[search_tool].freeze

      MCP_TOOL = "use_tool"

      CHUNKS = {
        "user_message_chunk" => %w[message user], "agent_message_chunk" => %w[message agent],
        "agent_thought_chunk" => %w[thinking]
      }.freeze

      DONE = %w[completed].freeze
      FAILED = %w[failed].freeze

      def self.paths(home_dir) = [ "#{home_dir}/.grok/sessions/*/*/updates.jsonl" ]

      def self.line_pattern
        '"sessionUpdate":"(user_message_chunk|agent_message_chunk|agent_thought_chunk|tool_call|tool_call_update|plan|' \
          'turn_completed)"'
      end

      def self.stored?(name) = name.to_s.end_with?("updates.jsonl")

      private

      def reset
        @seen = Hash.new(0)
      end

      def read(record, line)
        update = record.dig("params", "update")
        return unless update.is_a?(Hash)

        at = record["timestamp"].is_a?(Numeric) ? Time.at(record["timestamp"]).utc.iso8601 : nil
        kind = update["sessionUpdate"]
        if CHUNKS.key?(kind)
          chunk(CHUNKS[kind], text_of(update["content"]), line, at)
        elsif kind == "tool_call"
          tool_call(update, at)
        elsif kind == "tool_call_update"
          tool_update(update)
        elsif kind == "plan"
          plan(line_id(line), todos(update["entries"]), at)
        elsif kind == "turn_completed"
          turn_completed(update["stop_reason"].to_s, line, at)
        end
      end

      def line_id(line)
        digest = Digest::SHA256.hexdigest("#{@origin}\n#{line}")[0, 16]
        "#{digest}-#{@seen[digest] += 1}"
      end

      def chunk((type, role), text, line, at)
        return if text.empty?

        last = @entries.last
        if last && last[:chunk] && last[:type] == type && last[:role] == role
          last[:text] = clip("#{last[:text]}#{text}", MAX_TEXT)
        elsif type == "message"
          message(line_id(line), role, text, at, chunk: true)
        else
          thinking(line_id(line), text, at, chunk: true)
        end
      end

      def tool_call(update, at)
        input = update["rawInput"].is_a?(Hash) ? update["rawInput"] : {}
        meta = update.dig("_meta", "x.ai/tool")
        meta = {} unless meta.is_a?(Hash)
        name = meta["name"].presence || update["title"].to_s
        return hide(update["toolCallId"]) if HIDDEN_TOOLS.include?(name)
        return mcp_call(update["toolCallId"], input, at) if name == MCP_TOOL

        kind = name == "task" ? "agent" : KINDS.fetch((meta["kind"] || update["kind"]).to_s, "other")
        tool(id: update["toolCallId"], kind: kind, name: name, at: at,
             summary: summary(kind, input) || update["title"],
             detail: call_detail(kind, input, command: input["command"]),
             diff: diff(update["content"]), status: state(update["status"]), output: output(update))
      end

      def tool_update(update)
        id = update["toolCallId"].to_s
        call = entry(id)
        if call && call[:type] == "tool"
          call[:kind] = KINDS[update["kind"].to_s] if call[:kind] == "other" && KINDS.key?(update["kind"].to_s)
          call[:status] = state(update["status"]) if update["status"]
          call[:output] = clip(output(update), MAX_DETAIL).presence || call[:output]
          call[:diff] ||= clip(diff(update["content"]).to_s, MAX_DETAIL).presence
        elsif %w[completed failed].include?(update["status"])
          finish(id, failed: update["status"] == "failed", output: output(update))
        end
      end

      def mcp_call(id, input, at)
        server, name = input["tool_name"].to_s.split("__", 2)
        tool(id: id, kind: "other", name: name ? mcp(server, name) : server.to_s, at: at, detail: pretty(input["tool_input"]))
      end

      def turn_completed(reason, line, at)
        return if reason.blank? || reason == "end_turn"
        return stopped(line_id(line), at) if reason == "cancelled"

        notice(line_id(line), "The turn ended early: #{reason.tr('_', ' ')}.", at)
      end

      def summary(kind, input)
        case kind
        when "command" then input["description"].presence || input["command"]
        when "search" then input["pattern"] || input["query"]
        when "web" then input["url"] || input["query"]
        when "agent" then input["description"] || input["prompt"]
        else input["target_file"] || input["file_path"] || input["path"]
        end
      end

      def diff(content)
        Array(content).filter_map do |part|
          next unless part.is_a?(Hash) && part["type"] == "diff"

          part["oldText"].nil? ? marked("+", part["newText"]) : replacement(part["oldText"], part["newText"])
        end.join("\n").presence
      end

      def output(update)
        Array(update["content"]).filter_map do |part|
          text_of(part["content"]) if part.is_a?(Hash) && part["type"] == "content"
        end.join("\n")
      end

      def state(status) = call_status(status, done: DONE, failed: FAILED)
    end
  end
end
