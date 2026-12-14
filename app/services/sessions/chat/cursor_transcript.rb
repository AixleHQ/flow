# frozen_string_literal: true

module Sessions
  module Chat
    # Cursor's chats as chat entries. Cursor keeps a chat in a SQLite store of content-addressed
    # blobs, so the container's exporter (docker/cursor-cli/aixle-cursor-chat.py, run by
    # Agents::CursorCliAdapter#chat_export_command) appends its messages to
    # `~/.aixle/cursor-chat/<chat id>.jsonl`:
    #
    #   {"chat": id, "index": n, "message": {role, content: [...]}}   — the AI SDK's message shape
    #   {"chat": id, "rewind": n}   — the chat now holds only its first n messages, then what follows
    #
    # An assistant message holds text, thinking and `tool-call` parts; a `tool` message holds
    # their `tool-result`s, whose text says how a command exited. A user message wraps the
    # person's words in `<user_query>`; the context Cursor adds (`<user_info>`, reminders,
    # notifications) comes as user messages of its own. Messages carry no time.
    class CursorTranscript < Transcript
      KINDS = {
        "Shell" => "command",
        "Read" => "read", "LS" => "read",
        "Grep" => "search", "Glob" => "search", "SemanticSearch" => "search",
        "Write" => "write", "StrReplace" => "write", "Edit" => "write", "Delete" => "write", "EditNotebook" => "write",
        "WebSearch" => "web", "WebFetch" => "web",
        "Task" => "agent"
      }.freeze

      # Looking up an MCP tool's schema before calling it: bookkeeping, not work.
      HIDDEN_TOOLS = %w[GetDynamicTools].freeze

      PLAN_TOOLS = %w[CreatePlan TodoWrite].freeze

      QUERY = %r{<user_query>\s*(.*?)\s*</user_query>}m
      SUMMARY = /\A\s*<summary_content>/
      SHELL = /\AExit code: (-?\d+)\s*\n+Command output:\s*\n+```\n?(.*?)\n?```/m

      # A result carries no error flag: a failure says so in its first words.
      FAILED_RESULT = /\A(Error:|Tool not found:)/

      def self.paths(home_dir) = [ "#{home_dir}/.aixle/cursor-chat/*.jsonl" ]

      def self.line_pattern = '^\{"chat":'

      def self.stored?(name) = name.to_s.end_with?(".cursor-chat.jsonl")

      private

      def read(record, _line)
        chat = record["chat"].to_s
        if record.key?("rewind")
          rewind(chat, record["rewind"].to_i)
        elsif record["message"].is_a?(Hash)
          prefix = "#{chat}-#{record['index'].to_i}"
          started(prefix)
          read_message(prefix, record["message"])
        end
      end

      # The chat dropped its messages from `index` on: what this piece holds of them goes; an
      # earlier piece's cannot be reached from here.
      def rewind(chat, index)
        reread!
        dropped = @starts.select { |key, _| key.start_with?("#{chat}-") && key.split("-").last.to_i >= index }
        dropped.each_key { |key| @starts.delete(key) }
        drop_from(dropped.values.min) if dropped.any?
      end

      def read_message(prefix, message)
        parts = message["content"].is_a?(Array) ? message["content"] : [ { "type" => "text", "text" => message["content"].to_s } ]
        case message["role"]
        when "user" then user(prefix, parts)
        when "assistant" then parts.each_with_index { |part, i| assistant(prefix, i, part) if part.is_a?(Hash) }
        when "tool" then parts.each { |part| result(part) if part.is_a?(Hash) && part["type"] == "tool-result" }
        end
      end

      def user(prefix, parts)
        text = parts.filter_map { |part| part["text"] if part.is_a?(Hash) }.join("\n")
        if (query = text[QUERY, 1])
          message(prefix, "user", query, nil)
        elsif text.match?(SUMMARY)
          summarized(prefix, nil)
        end
      end

      def assistant(prefix, index, part)
        case part["type"]
        when "text" then message("#{prefix}-#{index}", "agent", part["text"], nil)
        when "reasoning" then thinking("#{prefix}-#{index}", part["text"], nil)
        when "tool-call" then tool_call(part)
        end
      end

      def tool_call(part)
        id = part["toolCallId"]
        name = part["toolName"].to_s
        args = part["args"].is_a?(Hash) ? part["args"] : {}
        return hide(id) if HIDDEN_TOOLS.include?(name)
        return plan(id, todos(args["todos"]), nil) if PLAN_TOOLS.include?(name)
        return dynamic(id, args) if name == "CallDynamicTool"

        kind = KINDS.fetch(name, "other")
        tool(id: id, kind: kind, name: name, at: nil, summary: summary(kind, args),
             detail: call_detail(kind, args, command: args["command"]), diff: diff(name, args))
      end

      # An MCP server's tool, named by its server (`namespace`) and tool.
      def dynamic(id, args)
        arguments = args["arguments"].is_a?(Hash) ? args["arguments"] : {}
        description = args.dig("mcpDetails", "description") if args["mcpDetails"].is_a?(Hash)
        tool(id: id, kind: "other", name: mcp(args["namespace"], args["toolName"]), at: nil,
             summary: description || args["description"], detail: pretty(arguments))
      end

      def result(part)
        text = text_of(part["result"])
        if (shell = text.match(SHELL))
          finish(part["toolCallId"], failed: shell[1].to_i.nonzero?, output: shell[2])
        else
          finish(part["toolCallId"], failed: part["isError"] == true || text.match?(FAILED_RESULT), output: text)
        end
      end

      def summary(kind, args)
        case kind
        when "command" then args["description"].presence || args["command"]
        when "search" then args["pattern"] || args["glob_pattern"] || args["query"]
        when "web" then args["url"] || args["query"] || args["search_term"]
        when "agent" then args["description"] || args["prompt"]
        else args["path"] || args["target_file"]
        end
      end

      def diff(name, args)
        case name
        when "StrReplace", "Edit" then replacement(args["old_string"], args["new_string"])
        when "Write" then marked("+", args["contents"] || args["content"])
        end
      end
    end
  end
end
