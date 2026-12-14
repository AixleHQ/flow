# frozen_string_literal: true

require "strscan"

module Sessions
  module Chat
    # GitHub Copilot CLI's session events (`~/.copilot/session-state/<id>/events.jsonl`) as
    # chat entries.
    #
    # Every line is `{id, timestamp, type, data}`, typed as the published copilot-sdk
    # session events are. An assistant message carries the tool calls it asks for
    # (`toolRequests`); each settles in a `tool.execution_complete` naming its
    # `toolCallId`. An MCP call names its server and tool apart, so the CLI's own
    # `<server>-<tool>` name is not taken apart here.
    #
    # Copilot keeps its todo list in a table of its own session database and changes it
    # with its `sql` tool (`INSERT INTO todos …`, `UPDATE todos SET status = 'done'`), so
    # those statements are read as the plan. An update only means something with the
    # rows inserted before it; a piece that holds the update alone asks for a whole read.
    class CopilotTranscript < Transcript
      KINDS = {
        "bash" => "command", "shell" => "command", "powershell" => "command",
        "read_bash" => "command", "write_bash" => "command", "stop_bash" => "command",
        "view" => "read", "read" => "read",
        "create" => "write", "edit" => "write", "str_replace_editor" => "write", "write" => "write",
        "grep" => "search", "glob" => "search", "rg" => "search",
        "web_fetch" => "web", "fetch" => "web", "web_search" => "web",
        "task" => "agent"
      }.freeze

      # Copilot reports its own intent through a tool; the UI it draws shows that as a
      # status line, never as a step.
      HIDDEN_TOOLS = %w[report_intent].freeze

      PLAN_TOOLS = %w[update_todo todo_write].freeze

      TODOS = /\A\s*(INSERT|UPDATE|DELETE|SELECT)\b.*?\btodos\b/im
      INSERT = /\AINSERT\s+(?:OR\s+\w+\s+)?INTO\s+todos\s*\(([^)]*)\)\s*VALUES\s*(.+)\z/im
      UPDATE = /\AUPDATE\s+todos\s+SET\s+(.+?)(?:\s+WHERE\s+(.+?))?\s*;?\s*\z/im
      DELETE = /\ADELETE\s+FROM\s+todos(?:\s+WHERE\s+(.+?))?\s*;?\s*\z/im
      ID_EQUALS = /\A\s*id\s*=\s*('(?:[^']|'')*'|[\w.-]+)\s*\z/i
      ID_IN = /\A\s*id\s+IN\s*\(([^)]*)\)\s*\z/i

      SHELL_TRAILER = /\n?<shellId: [^>]*>\s*\z/

      def self.paths(home_dir) = [ "#{home_dir}/.copilot/session-state/*/events.jsonl" ]

      def self.line_pattern
        '"type":"(user\.message|assistant\.(message|reasoning)|tool\.execution_(start|complete)|' \
          'session\.(error|compaction_complete)|abort)"'
      end

      def self.stored?(name) = name.to_s.end_with?(".events.jsonl")

      private

      def reset
        @todos = {}
      end

      def read(record, _line)
        data = record["data"].is_a?(Hash) ? record["data"] : {}
        id = record["id"]
        at = record["timestamp"]
        case record["type"]
        when "user.message" then message(id, "user", data["content"], at)
        when "assistant.message" then assistant(id, data, at)
        when "assistant.reasoning" then thinking(data["reasoningId"] || id, data["content"], at)
        when "tool.execution_start" then call(data, at) unless entry(data["toolCallId"].to_s)
        when "tool.execution_complete" then complete(data)
        when "session.error" then failure(id, data["message"], at)
        when "session.compaction_complete" then summarized(id, at)
        when "abort" then stopped(id, at)
        end
      end

      def assistant(id, data, at)
        thinking("#{id}-thought", data["reasoningText"], at)
        message(data["messageId"] || id, "agent", data["content"], at)
        Array(data["toolRequests"]).each { |request| call(request, at) if request.is_a?(Hash) }
      end

      def call(data, at)
        id = data["toolCallId"]
        name = (data["name"] || data["toolName"]).to_s
        args = data["arguments"].is_a?(Hash) ? data["arguments"] : {}
        return hide(id) if HIDDEN_TOOLS.include?(name)
        return plan(id, todos(args["todos"]), at) if PLAN_TOOLS.include?(name)
        return todo_statement(id, args["query"].to_s, at) if name == "sql" && args["query"].to_s.match?(TODOS)

        if data["mcpServerName"].present?
          return tool(id: id, kind: "other", name: mcp(data["mcpServerName"], data["mcpToolName"] || name),
                      detail: pretty(args), at: at)
        end

        kind = KINDS.fetch(name, "other")
        command = data.dig("shellToolInfo", "displayCommand").presence || args["command"]
        tool(id: id, kind: kind, name: name, at: at,
             summary: kind == "command" ? args["description"].presence || command : summary(args),
             detail: call_detail(kind, args, command: command), diff: diff(name, args))
      end

      def summary(args)
        args["path"] || args["file_path"] || args["pattern"] || args["url"] || args["query"] || args["description"]
      end

      def diff(name, args)
        return marked("+", args["file_text"] || args["content"]) if name == "create"

        old_text = args["old_str"] || args["old_string"]
        new_text = args["new_str"] || args["new_string"]
        replacement(old_text, new_text) if old_text || new_text
      end

      def complete(data)
        result = data["result"].is_a?(Hash) ? data["result"] : {}
        output = data.dig("error", "message").presence || text_of(result["content"]).sub(SHELL_TRAILER, "")
        failed = data["success"] == false || data.dig("shellExecution", "exitCode").to_i.nonzero?
        finish(data["toolCallId"], failed: failed, output: output)
      end

      def todo_statement(id, query, at)
        hide(id)
        query = query.strip
        changed = if (insert = INSERT.match(query))
          insert_todos(insert[1].split(",").map { |c| c.strip.downcase }, sql_rows(insert[2]))
        elsif (update = UPDATE.match(query))
          return reread! if @todos.empty?

          update_todos(sql_assignments(update[1]), update[2])
        elsif (delete = DELETE.match(query))
          delete_todos(delete[1])
        end
        plan(id, @todos.values.map { |t| [ t[:title], t[:status] ] }, at) if changed
      end

      def insert_todos(columns, rows)
        rows.each do |row|
          values = columns.zip(row).to_h
          key = values["id"] || "row-#{@todos.size}"
          @todos[key] = { title: values["title"] || values["description"], status: values["status"] }
        end
        rows.any?
      end

      def update_todos(assignments, where)
        ids = todo_ids(where)
        return false if ids == :unknown

        (ids || @todos.keys).each do |key|
          next unless @todos[key]

          @todos[key][:status] = assignments["status"] if assignments.key?("status")
          @todos[key][:title] = assignments["title"] if assignments.key?("title")
        end
        true
      end

      def delete_todos(where)
        ids = todo_ids(where)
        return false if ids == :unknown

        ids ? ids.each { |key| @todos.delete(key) } : @todos.clear
        true
      end

      # nil: every row. :unknown: any condition but one on the id alone.
      def todo_ids(where)
        return nil if where.blank?

        ids = where[ID_EQUALS, 1] || where[ID_IN, 1]
        ids ? sql_rows("(#{ids})").flatten : :unknown
      end

      def sql_assignments(text)
        text.scan(/(\w+)\s*=\s*'((?:[^']|'')*)'/).to_h { |column, value| [ column.downcase, value.gsub("''", "'") ] }
      end

      # The tuples of a VALUES list: quoted strings, with '' for a quote, and bare words.
      def sql_rows(text)
        rows = []
        row = nil
        scanner = StringScanner.new(text)
        until scanner.eos?
          if row.nil?
            row = [] if scanner.scan(/\s*,?\s*\(/)
            scanner.getch if row.nil?
          elsif scanner.scan(/\s*\)/)
            rows << row
            row = nil
          elsif scanner.scan(/\s*,?\s*'((?:[^']|'')*)'/)
            row << scanner[1].gsub("''", "'")
          elsif scanner.scan(/\s*,?\s*([\w.-]+)/)
            row << scanner[1]
          else
            scanner.getch
          end
        end
        rows
      end
    end
  end
end
