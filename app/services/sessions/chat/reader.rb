# frozen_string_literal: true

module Sessions
  module Chat
    # The conversation of one session: from its container while it runs, from the
    # transcript Sessions::LogCollector stored once it ended.
    #
    # A running session is polled, and its transcript only grows, so a read takes the
    # cursor the previous one returned and reads only what was appended since: a few
    # kilobytes instead of the whole conversation, which an hour-long session puts at
    # 1.2 MB. The answer then carries only the new entries and the updates of earlier
    # ones; `reset` says the caller should drop what it had instead.
    #
    # status:
    #   :ok          — entries read (possibly none)
    #   :unsupported — this runtime has no transcript parser
    #   :unavailable — the container did not answer, or is gone and nothing was stored
    class Reader
      Result = Data.define(:status, :live, :entries, :updates, :cursor, :reset, :commands)

      # A first read of one file: the newest this many bytes of its conversation lines.
      MAX_BYTES = 8.megabytes

      # A later read of one file: at most this much of what was appended. Whatever is
      # left comes with the next read.
      CHUNK_BYTES = 4.megabytes

      FILE_MARKER = "__aixle_transcript__"
      MARKER_LINE = /\n#{FILE_MARKER} (\S+) (\d+) (full|delta)\n/

      # What a cursor may name: a path the container's own glob produced. Anything else
      # in a cursor is dropped, and that file is read from the start again.
      SAFE_PATH = %r{\A[A-Za-z0-9._/%-]{1,300}\z}

      # Only the newest this many transcript files are read, so a cursor names no more.
      MAX_FILES = 20

      REDACTED_FIELDS = %i[text summary detail diff output].freeze

      def initialize(session, cursor: nil, runtime: nil)
        @session = session
        @cursor = cursor
        @runtime = runtime
      end

      def call
        transcript = Chat.transcript_for_session(session)
        return empty(:unsupported, live: false) unless transcript

        live? ? read_live(transcript) : read_stored(transcript)
      end

      private

      attr_reader :session

      def live?
        !(session.concluded? || session.suspended? || session.restored?) && session.container_id.present?
      end

      def empty(status, live:)
        Result.new(status: status, live: live, entries: [], updates: [], cursor: nil, reset: true, commands: [])
      end

      # A live read that failed: what the caller holds stays, and the next read picks up
      # where this one would have.
      def unchanged
        Result.new(status: :unavailable, live: true, entries: [], updates: [], cursor: @cursor, reset: false,
                   commands: commands)
      end

      # One exec for every file: the pod-exec handshake is the expensive part.
      def read_live(transcript)
        runtime = @runtime || ContainerRuntime.for_session(session)
        container = runtime.resolve_container(session.container_id)
        return unchanged if container.blank?

        offsets = known_offsets(transcript)
        stdout, _stderr, exit_code = runtime.exec!(container, [ "/bin/sh", "-c", script(transcript, offsets) ],
                                                   stdout: true, stderr: true)
        return unchanged unless exit_code.to_i.zero?

        pieces, cursor = split(Array(stdout).join.b, offsets)
        parsed = pieces.map do |origin, body|
          transcript.parse(body.dup.force_encoding(Encoding::UTF_8), origin: origin)
        end
        return read_live_whole(transcript) if offsets.any? && parsed.any?(&:reread)

        result(parsed, live: true, cursor: cursor, reset: offsets.empty?)
      rescue ContainerRuntime::ContainerUnreachableError
        unchanged
      end

      def read_live_whole(transcript)
        @cursor = nil
        read_live(transcript)
      end

      # The globs go in unquoted for the container's shell to expand: they are parser
      # constants. A cursor's paths go in single-quoted, once SAFE_PATH and the globs have
      # vouched for them.
      #
      # A read stops at the last whole line, since the CLI may be writing the next one, and
      # the cursor points there. A piece with no line end in CHUNK_BYTES is one overlong
      # line: it is passed over rather than waited on for good.
      def script(transcript, offsets)
        cases = offsets.map { |path, offset| "'#{path}') off=#{offset} ;;" }.join(" ")
        pattern = transcript.line_pattern
        <<~SH.squish
          #{"#{adapter.chat_export_command} >/dev/null 2>&1;" if adapter.chat_export_command && !session.chat_interface?}
          t=$(mktemp);
          whole() { p=0; if [ "$2" -gt 0 ] && [ "$(tail -c 1 "$1" | wc -l)" -eq 0 ]; then p=$(tail -n 1 "$1" | wc -c); fi; echo $(($2 - p)); };
          ls -1t #{transcript.paths(adapter.home_dir).join(' ')} 2>/dev/null | head -n #{MAX_FILES} | sort | while IFS= read -r f; do
            [ -f "$f" ] || continue;
            size=$(wc -c < "$f");
            off=; case "$f" in #{cases} *) ;; esac;
            if [ -n "$off" ] && [ "$off" -le "$size" ]; then
              tail -c +$((off + 1)) "$f" | head -c #{CHUNK_BYTES} > "$t";
              n=$(wc -c < "$t"); w=$(whole "$t" "$n");
              if [ "$w" -eq 0 ] && [ "$n" -ge #{CHUNK_BYTES} ]; then w=$n; fi;
              printf '\\n#{FILE_MARKER} %s %s delta\\n' "$f" "$((off + w))";
              head -c "$w" "$t" | grep -h -E '#{pattern}';
            else
              end=$(whole "$f" "$size");
              printf '\\n#{FILE_MARKER} %s %s full\\n' "$f" "$end";
              head -c "$end" "$f" | grep -h -E '#{pattern}' | tail -c #{MAX_BYTES};
            fi;
          done;
          rm -f "$t"; :
        SH
      end

      def split(raw, offsets)
        pieces = []
        cursor = {}
        raw.split(MARKER_LINE).drop(1).each_slice(4) do |path, number, mode, body|
          pieces << [ "#{path}@#{mode == 'delta' ? offsets[path] : 0}", body.to_s ]
          cursor[path] = number.to_i
        end
        [ pieces, cursor.select { |path, _| path.match?(SAFE_PATH) } ]
      end

      def read_stored(transcript)
        logs = session.session_logs.select { |log| transcript.stored?(log.name) && log.file }
        return empty(:unavailable, live: false) if logs.empty?

        pattern = Regexp.new(transcript.line_pattern)
        parsed = logs.map { |log| transcript.parse(conversation(log, pattern), origin: log.name) }
        result(parsed, live: false, cursor: nil, reset: true)
      end

      def conversation(log, pattern)
        lines = []
        bytes = 0
        Sessions::LogSource.new(log.file, size: log.file_size || log.file.size).each_line do |line|
          next unless line.match?(pattern)

          lines << line
          bytes += line.bytesize
          bytes -= lines.shift.bytesize while bytes > MAX_BYTES && lines.size > 1
        end
        lines.join
      end

      def result(parsed, live:, cursor:, reset:)
        entries = in_order(parsed).flat_map(&:entries)
        updates = parsed.flat_map(&:updates)
        Result.new(status: :ok, live: live, entries: redact(entries), updates: redact(updates),
                   cursor: cursor && Reader.encode(cursor), reset: reset, commands: commands)
      end

      # The CLI's own commands sent from the chat (Sessions::ChatInput), all of them on every
      # read: the transcript has none of them, and the view places them by their time.
      def commands
        return [] if session.chat_interface?

        redact(Array(session.chat_commands).each_with_index.map do |command, i|
          { id: "command-#{i}", text: command["text"].to_s, at: command["at"] }
        end)
      end

      # Several transcript files (a restored session starts a new one) read as one
      # conversation, one after another, each in its own order: not every entry has a time
      # (an OpenCode reply's text), and a CLI's times need not rise line by line. sort_by is
      # not stable, hence the index.
      def in_order(parsed)
        parsed.each_with_index.sort_by { |piece, index| [ piece.entries.find { |e| e[:at] }&.dig(:at).to_s, index ] }.map(&:first)
      end

      def redact(entries)
        redactor = SecretRedactor.for_session(session)
        return entries unless redactor.any?

        entries.each do |entry|
          REDACTED_FIELDS.each { |field| entry[field] = redactor.call(entry[field]) if entry[field].is_a?(String) }
          Array(entry[:items]).each { |item| item[:text] = redactor.call(item[:text]) }
        end
      end

      def known_offsets(transcript)
        globs = transcript.paths(adapter.home_dir)
        Reader.decode(@cursor).select do |path, offset|
          offset.is_a?(Integer) && offset >= 0 && path.match?(SAFE_PATH) &&
            globs.any? { |glob| File.fnmatch?(glob, path, File::FNM_PATHNAME) }
        end.first(MAX_FILES).to_h
      end

      def adapter = @adapter ||= AgentCredentialsService.for(session.agent_type).adapter

      class << self
        def encode(offsets) = Base64.urlsafe_encode64(offsets.to_json, padding: false)

        def decode(value)
          return {} if value.blank?

          parsed = JSON.parse(Base64.urlsafe_decode64(value.to_s))
          parsed.is_a?(Hash) ? parsed : {}
        rescue ArgumentError, JSON::ParserError
          {}
        end
      end
    end
  end
end
