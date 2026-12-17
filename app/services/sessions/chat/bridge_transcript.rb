# frozen_string_literal: true

require "digest"

module Sessions
  module Chat
    # What Sessions::Chat::Bridge recorded of a chat-interface session
    # (`~/.aixle/chat/events.jsonl`) as chat entries, whichever CLI ran in it.
    #
    # Every line is `{at, update}`, `update` an ACP `session/update` object, or one of the
    # bridge's own: `turn_end` {stopReason}, `notice` {level, kind, text}, `usage`,
    # `session_started`. The bridge writes each message the person sent as one
    # `user_message_chunk`; the agent's text and thinking come in chunks with no id, joined
    # here into one entry each.
    #
    # Tool calls differ by CLI within ACP. The bridge's Claude Code and Codex dialects name
    # a call and its Flow kind in `_meta.aixle`; Grok Build in `_meta["x.ai/tool"]`;
    # Antigravity and OpenCode put `name` (and Antigravity `args`) beside the ACP fields;
    # Cursor and Grok send the command in a later update than the call. What acts on what
    # comes from the call's input where there is one, since titles range from a sentence
    # (Kiro) to the tool's name ("Terminal").
    class BridgeTranscript < Transcript
      ACP_KINDS = {
        "execute" => "command", "read" => "read", "edit" => "write", "delete" => "write", "move" => "write",
        "search" => "search", "fetch" => "web"
      }.freeze

      # Grok Build's own kind of a call (`_meta["x.ai/tool"]`) adds `write` to ACP's.
      GROK_KINDS = ACP_KINDS.merge("write" => "write").freeze

      # Grok Build calls an MCP server's tool through a tool of its own.
      GROK_MCP_TOOL = "use_tool"

      FLOW_KINDS = %w[command read write search web agent other].freeze

      AGENT_TOOLS = %w[task Task Agent general-task-execution].freeze

      # Grok Build looks an MCP tool up before calling it: bookkeeping, not work.
      HIDDEN_TOOLS = %w[search_tool].freeze

      # How each CLI names an MCP server's tool over ACP, measured on our pins: Kiro
      # `@server/tool`, Antigravity `mcp_server_tool`, Gemini `tool (server MCP Server)`,
      # Cursor `server: tool` once the call's input has come ("MCP: tool" before), and, for
      # a server whose name has a hyphen as Flow's own do, Copilot `server-tool` and OpenCode
      # `server_tool`. Copilot's goes first: OpenCode's would split `aixle-tools-finish_session`
      # at the underscore.
      MCP_NAMES = [
        %r{\A@(?<server>[^/\s]+)/(?<tool>\S+)\z},
        /\Amcp_(?<server>[^_]+)_(?<tool>.+)\z/,
        /\A(?<tool>\S+) \((?<server>[^()]+) MCP Server\)\z/,
        /\A(?<server>(?!MCP:)[\w.-]+): (?<tool>\S+)\z/,
        /\A(?<server>[a-z0-9]+(?:-[a-z0-9]+)+)-(?<tool>[a-z0-9_]+)\z/,
        /\A(?<server>[a-z0-9]+(?:-[a-z0-9]+)+)_(?<tool>\w+)\z/
      ].freeze

      CHUNKS = { "agent_message_chunk" => %w[message agent], "agent_thought_chunk" => %w[thinking] }.freeze

      COMMANDS_UPDATE = "available_commands_update"
      MAX_COMMANDS = 300

      STOP_NOTICES = { "max_tokens" => "the answer reached its length limit",
                       "max_turn_requests" => "the turn reached its limit of steps",
                       "refusal" => "the model refused to go on" }.freeze

      def self.paths(home_dir) = [ "#{home_dir}/#{Bridge::DIR}/events.jsonl" ]

      def self.line_pattern
        '"sessionUpdate":"(user_message_chunk|agent_message_chunk|agent_thought_chunk|tool_call|tool_call_update|plan|' \
          "turn_end|notice|#{COMMANDS_UPDATE})\""
      end

      # The line the CLI last listed its commands on. It is written when the session starts,
      # so a read that keeps only the newest part of a long conversation looks for it apart.
      def self.commands_pattern = "\"sessionUpdate\":\"#{COMMANDS_UPDATE}\""

      def self.stored?(name) = name.to_s == Bridge::LOG_NAME

      private

      def reset
        @seen = Hash.new(0)
        @titled = Set.new
      end

      def read(record, line)
        update = record["update"]
        return unless update.is_a?(Hash)

        at = record["at"].is_a?(String) ? record["at"] : nil
        case update["sessionUpdate"]
        when "user_message_chunk" then message(line_id(line), "user", text_of(update["content"]), at)
        when *CHUNKS.keys then chunk(CHUNKS[update["sessionUpdate"]], text_of(update["content"]), line, at)
        when "tool_call" then tool_call(update, at)
        when "tool_call_update" then tool_update(update)
        when "plan" then plan(line_id(line), todos(update["entries"]), at)
        when "turn_end" then turn_end(update["stopReason"].to_s, line, at)
        when "notice" then bridge_notice(update, line, at)
        when COMMANDS_UPDATE then @commands = commands(update["availableCommands"])
        end
      end

      def commands(list)
        Array(list).filter_map do |command|
          next unless command.is_a?(Hash) && command["name"].is_a?(String)

          name = command["name"].delete_prefix("/").strip
          next if name.empty?

          { name: clip(name, MAX_SUMMARY), description: short(command["description"]), hint: short(command["hint"]) }
        end.uniq { |command| command[:name] }.first(MAX_COMMANDS)
      end

      def short(value) = (clip(value.strip, MAX_SUMMARY) if value.is_a?(String) && value.strip.present?)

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
          message(line_id(line), role, text, at, chunk: true) unless text.strip.empty?
        else
          thinking(line_id(line), text, at, chunk: true)
        end
      end

      def tool_call(update, at)
        id = update["toolCallId"].to_s
        name = tool_name(update)
        return hide(id) if HIDDEN_TOOLS.include?(name)

        input = input_of(update)
        name, input = name == GROK_MCP_TOOL ? mcp_call(input) : mcp_of(update, name, input) || [ name, input ]
        kind = flow_kind(update, name)
        found = summary(kind, input)
        @titled << id unless found
        tool(id: id, kind: kind, name: name, at: at,
             summary: found || (title(update) unless mcp?(name)),
             detail: call_detail(kind, input, command: command_of(input), prompt: input["prompt"]),
             diff: diff(update["content"]), status: state(update["status"]), output: (output(update) if done?(update["status"])))
      end

      def tool_update(update)
        id = update["toolCallId"].to_s
        call = entry(id)
        unless call && call[:type] == "tool"
          return finish(id, failed: update["status"] == "failed", output: output(update)) if done?(update["status"])

          return
        end

        input = input_of(update)
        call[:kind] = ACP_KINDS[update["kind"].to_s] if call[:kind] == "other" && ACP_KINDS.key?(update["kind"].to_s)
        rename(call, update, input) if call[:kind] == "other" && !mcp?(call[:name])
        retitle(call, id, input, update)
        call[:detail] ||= clip(call_detail(call[:kind], input, command: command_of(input), prompt: input["prompt"]).to_s, MAX_DETAIL).presence
        call[:status] = state(update["status"]) if update["status"]
        call[:output] = clip(output(update), MAX_DETAIL).presence || call[:output]
        call[:diff] ||= clip(diff(update["content"]).to_s, MAX_DETAIL).presence
      end

      # The first update of a call may know only the tool's name ("shell", "Terminal"); what
      # it acts on arrives with a later one.
      def retitle(call, id, input, update)
        found = summary(call[:kind], input)
        text = clip((found || (title(update) unless mcp?(call[:name]))).to_s.squish, MAX_SUMMARY).presence
        return unless text && (call[:summary].nil? || @titled.include?(id))

        call[:summary] = text
        @titled.delete(id) if found
      end

      def rename(call, update, input)
        name, args = mcp_of(update, update["title"].to_s, input)
        return unless name

        call[:name] = name
        call[:summary] = nil if @titled.include?(call[:id])
        call[:detail] = clip(pretty(args).to_s, MAX_DETAIL).presence || call[:detail]
      end

      # [name, arguments] of a call to an MCP server's tool, or nil. Cursor gives the server
      # and the tool in the call's input; Gemini gives the arguments as the call's content.
      def mcp_of(update, name, input)
        if input["providerIdentifier"].present? && input["toolName"].present?
          return [ mcp(input["providerIdentifier"], input["toolName"]), input["args"].is_a?(Hash) ? input["args"] : {} ]
        end
        return if mcp?(name)

        found = MCP_NAMES.lazy.filter_map { |pattern| pattern.match(name) }.first
        return unless found && (update["kind"].to_s == "other" || update["kind"].blank?)

        [ mcp(found[:server], found[:tool]), input.presence || json_content(update["content"]) ]
      end

      def mcp?(name) = name.to_s.start_with?("mcp__")

      def json_content(content)
        value = JSON.parse(output({ "content" => content }))
        value.is_a?(Hash) ? value : {}
      rescue JSON::ParserError
        {}
      end

      def turn_end(reason, line, at)
        return stopped(line_id(line), at) if reason == "cancelled"

        why = STOP_NOTICES[reason]
        notice(line_id(line), "The turn ended early: #{why}.", at) if why
      end

      def bridge_notice(update, line, at)
        text = update["text"].to_s
        return summarized(line_id(line), at) if update["kind"] == "compacted"
        return failure(line_id(line), text, at) if update["level"] == "error"

        notice(line_id(line), text, at) if text.present?
      end

      def tool_name(update)
        meta = update["_meta"].is_a?(Hash) ? update["_meta"] : {}
        own = meta.dig("aixle", "name") || (meta["x.ai/tool"].is_a?(Hash) && meta["x.ai/tool"]["name"])
        (own.presence || update["name"].presence || update["title"]).to_s
      end

      def flow_kind(update, name)
        meta = update["_meta"].is_a?(Hash) ? update["_meta"] : {}
        own = meta.dig("aixle", "kind")
        return own if FLOW_KINDS.include?(own)
        return "agent" if AGENT_TOOLS.include?(name)

        grok = meta["x.ai/tool"].is_a?(Hash) ? GROK_KINDS[meta["x.ai/tool"]["kind"].to_s] : nil
        grok || ACP_KINDS.fetch(update["kind"].to_s, "other")
      end

      def input_of(update)
        input = update["rawInput"].is_a?(Hash) ? update["rawInput"] : nil
        input || (update["args"].is_a?(Hash) ? update["args"] : {})
      end

      def mcp_call(input)
        server, tool = input["tool_name"].to_s.split("__", 2)
        name = tool ? mcp(server, tool) : server.to_s
        [ name, input["tool_input"].is_a?(Hash) ? input["tool_input"] : {} ]
      end

      def command_of(input) = input["command"] || input["CommandLine"] || input["cmd"]

      def summary(kind, input)
        value = case kind
        when "command" then input["description"].presence || input["toolSummary"].presence || command_of(input)
        when "search" then input["pattern"] || input["query"] || input["Query"]
        when "web" then input["url"] || input["query"] || input["Url"]
        when "agent" then input["description"] || input["prompt"]
        else input["file_path"] || input["path"] || input["filePath"] || input["target_file"] || input["AbsolutePath"] ||
               input["TargetFile"] || input["toolSummary"]
        end
        value.is_a?(String) ? value.presence : nil
      end

      def title(update) = update["title"].to_s.delete("`").presence

      def diff(content)
        Array(content).filter_map do |part|
          next unless part.is_a?(Hash) && part["type"] == "diff"
          next unified(part["unified"]) if part["unified"]

          part["oldText"].nil? ? marked("+", part["newText"]) : replacement(part["oldText"], part["newText"])
        end.join("\n").presence
      end

      def output(update)
        texts = Array(update["content"]).filter_map do |part|
          text_of(part["content"]) if part.is_a?(Hash) && part["type"] == "content"
        end
        raw = update["rawOutput"]
        texts << (raw.is_a?(Hash) ? [ raw["stdout"], raw["stderr"], raw["output"] ].compact.join("\n") : raw.to_s) if raw
        texts.compact_blank.join("\n")
      end

      def done?(status) = %w[completed failed].include?(status)

      def state(status) = call_status(status, done: %w[completed], failed: %w[failed])
    end
  end
end
