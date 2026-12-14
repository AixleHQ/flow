# frozen_string_literal: true

module Sessions
  module Chat
    # What every transcript parser shares: building the entries Sessions::Chat names, and
    # the rules that let a transcript be read in pieces.
    #
    # A subclass declares where its CLI keeps the transcript and which lines carry the
    # conversation, and reads one decoded line at a time in #read.
    #
    # Sessions::Chat::Reader reads a running session's transcript in pieces, so:
    #   - an entry's id comes from its own line, never from a count kept across lines;
    #   - a line that repeats an id replaces that entry (CLIs rewrite a record as it fills);
    #   - a result whose call was in an earlier piece becomes an update of that call.
    class Transcript
      MAX_TEXT = 20_000
      MAX_DETAIL = 4_000
      MAX_SUMMARY = 200

      PLAN_STATUSES = { "pending" => "pending", "in_progress" => "in_progress", "completed" => "completed",
                        "done" => "completed" }.freeze

      # Calls whose summary and diff say all there is; their arguments are not shown.
      QUIET_KINDS = %w[read write search].freeze

      STOPPED_TEXT = "Stopped by the person."
      SUMMARIZED_TEXT = "The earlier part of the conversation was summarized to free up memory."
      FAILED_TEXT = "The agent hit an error."

      class << self
        # Globs, under the CLI's home directory, of the files one session's transcript is in.
        def paths(_home_dir) = raise(NotImplementedError)

        # Whether a SessionLog of this runtime, by its stored name, is that transcript.
        def stored?(_name) = raise(NotImplementedError)

        # An extended regexp a conversation line matches, for grep in the container and
        # the same filter over a stored copy. Everything else in these files (request
        # bookkeeping, prompt snapshots, usage) is most of their bytes.
        def line_pattern = raise(NotImplementedError)

        # `origin` names where the text starts (a file and an offset in it), for a format
        # whose lines carry no id of their own.
        def parse(text, origin: nil) = new.parse(text, origin: origin)

        # What Aixle itself types into the agent's prompt, by what it says to the person. The
        # CLI records it as the person's message; a page's message names come first, since
        # they may follow the page's start prompt in the same text.
        def flow_prompts
          @flow_prompts ||= {
            "New messages on the page:" => "Visitors wrote on the page.",
            "New message on the page:" => "A visitor wrote on the page.",
            "New review feedback on the page:" => "A reviewer left feedback on the page.",
            "A verdict closed the review on the page:" => "A verdict closed the page's review.",
            Pages::Delivery::STARTED_PROMPT => "Aixle told the page agent that its session started.",
            Sessions::Checks::TurnEnd::MESSAGE => "Aixle reminded the agent that this automatic session is not finished.",
            Agents::BaseAdapter::AUTH_RESUME_PROMPT => "Aixle renewed the agent's sign-in and asked it to go on."
          }.freeze
        end
      end

      def parse(text, origin: nil)
        @origin = origin
        @entries = []
        @index = {}
        @updates = {}
        @hidden = Set.new
        @starts = {}
        @reread = false
        reset
        text.to_s.each_line { |line| read_line(line) }
        Parsed.new(entries: @entries, updates: @updates.values, reread: @reread)
      end

      private

      def read(_record, _line) = raise(NotImplementedError)

      def reset; end

      # A tail read starts mid-line, and the CLI may be mid-write on the last one. A line of
      # a shape the parser does not know (a release changed a field's type) is passed over
      # the same way, so it cannot take the rest of the chat down with it.
      def read_line(line)
        record = JSON.parse(line)
        read(record, line) if record.is_a?(Hash)
      rescue JSON::ParserError, TypeError, NoMethodError
        nil
      end

      def put(entry)
        if (at = @index[entry[:id]])
          @entries[at] = entry
        else
          @index[entry[:id]] = @entries.size
          @entries << entry
        end
        entry
      end

      def entry(id) = (at = @index[id]) && @entries[at]

      def message(id, role, text, at, **extra)
        text = text.to_s
        return if text.blank?

        flow = role == "user" && Transcript.flow_prompts.find { |prompt, _| text.include?(prompt) }
        return notice(id, flow.last, at) if flow

        put({ id: id.to_s, type: "message", role: role, text: clip(text, MAX_TEXT), at: at, **extra })
      end

      # Recent CLIs often keep only a signature of a thought, and Kiro 3.8.1 writes "..." for
      # one it hides: nothing to show then.
      def thinking(id, text, at, **extra)
        text = text.to_s
        return if text.blank? || text.match?(/\A[\s.…]*\z/)

        put({ id: id.to_s, type: "thinking", text: clip(text, MAX_TEXT), at: at, **extra })
      end

      def notice(id, text, at)
        put({ id: id.to_s, type: "notice", text: clip(text.to_s, MAX_DETAIL), at: at })
      end

      def stopped(id, at) = notice(id, STOPPED_TEXT, at)

      def summarized(id, at) = notice(id, SUMMARIZED_TEXT, at)

      def failure(id, text, at) = notice(id, text.presence || FAILED_TEXT, at)

      def plan(id, items, at)
        items = Array(items).filter_map do |text, status|
          next if text.blank?

          { text: clip(text.to_s.squish, MAX_SUMMARY), status: PLAN_STATUSES.fetch(status.to_s, "pending") }
        end
        put({ id: id.to_s, type: "plan", items: items, at: at })
      end

      # A CLI's todo list as plan items: [[text, status], …].
      def todos(list, text: "content", status: "status")
        Array(list).filter_map { |item| [ item[text], item[status] ] if item.is_a?(Hash) }
      end

      def tool(id:, kind:, name:, at:, summary: nil, detail: nil, diff: nil, status: "running", output: nil)
        put({ id: id.to_s, type: "tool", kind: kind, name: name.to_s,
              summary: clip(summary.to_s.squish, MAX_SUMMARY).presence,
              detail: clip(detail.to_s, MAX_DETAIL).presence,
              diff: clip(diff.to_s, MAX_DETAIL).presence,
              status: status, output: clip(output.to_s, MAX_DETAIL).presence, at: at })
      end

      # What a call shows under its summary: a command's script, a helper's prompt, or the
      # arguments of any other call.
      def call_detail(kind, args, command: nil, prompt: nil)
        return command if kind == "command"
        return if QUIET_KINDS.include?(kind)

        (kind == "agent" && prompt) || pretty(args)
      end

      def call_status(status, done:, failed:)
        if done.include?(status) then "done"
        elsif failed.include?(status) then "failed"
        else "running"
        end
      end

      # A call nobody needs to see; its result is then dropped too.
      def hide(id) = @hidden << id.to_s

      def finish(id, failed:, output: nil)
        id = id.to_s
        result = { status: failed ? "failed" : "done", output: clip(output.to_s, MAX_DETAIL).presence }
        found = entry(id)
        return found.merge!(result) if found && found[:type] == "tool"
        return if found || id.blank? || @hidden.include?(id)

        @updates[id] = { id: id, **result }
      end

      # A line that takes back what came before it, or that only means something with
      # what came before: whoever kept an earlier piece must read the whole transcript again.
      def reread!
        @reread = true
      end

      # Where the record `key` started in the entries, for a CLI that takes back a record
      # and everything after it.
      def started(key) = @starts[key.to_s] ||= @entries.size

      def drop_from(position)
        @entries.slice!(position..)
        @index = @entries.each_with_index.to_h { |e, i| [ e[:id], i ] }
        @starts.reject! { |_, at| at > position }
      end

      def mcp(server, tool) = "mcp__#{server}__#{tool}"

      # `mcp_<server>_<tool>`, as several CLIs flatten an MCP tool's name. Server names in
      # Flow use hyphens, so the first underscore after the prefix ends the server.
      def flat_mcp(name)
        match = /\Amcp_([^_]+)_(.+)\z/.match(name.to_s)
        match ? mcp(match[1], match[2]) : name.to_s
      end

      def marked(sign, text) = text.to_s.lines.map { |line| "#{sign}#{line.chomp}" }.join("\n")

      def replacement(old_text, new_text) = [ marked("-", old_text), marked("+", new_text) ].compact_blank.join("\n")

      # A unified diff in the shape Sessions::Chat names: its changed lines only. A file's
      # `---`/`+++` header comes before its first hunk; inside a hunk such a line is a change.
      def unified(diff)
        in_hunk = false
        diff.to_s.lines.filter_map do |line|
          in_hunk = false if line.start_with?("diff ", "Index: ")
          in_hunk ||= line.start_with?("@@")
          next if !in_hunk && line.start_with?("+++", "---")

          line.chomp if line.start_with?("+", "-")
        end.join("\n")
      end

      def pretty(value)
        return if value.blank?

        value.is_a?(String) ? value : JSON.pretty_generate(value)
      end

      def text_of(content)
        case content
        when String then content
        when Array then content.filter_map { |part| text_of(part) }.join("\n")
        when Hash then content["text"].is_a?(String) ? content["text"] : text_of(content["content"])
        end.to_s
      end

      def clip(text, limit)
        text.length > limit ? "#{text[0, limit]}…" : text
      end
    end
  end
end
