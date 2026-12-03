# frozen_string_literal: true

module Sessions
  # A session's whole stored terminal log, secrets masked and ANSI sequences
  # stripped. One service behind the in-session `session_log_full` tool, which
  # writes it to a file in the caller's workspace, and the personal
  # `get_session_log_full` tool, which hands it out as a download link.
  #
  # Only an ended session has one: the log is stored when the session's
  # container is cleaned up, so a session still running answers with
  # Unavailable and `session_log` (the live tail) is the way to read it.
  class FullLog
    class Unavailable < StandardError; end

    Result = Struct.new(:text, :line_count, :bytesize, keyword_init: true)

    LOG_NAME = "terminal_output.log"

    # The text is built in memory and then crosses a runtime upload or a storage
    # write, so a log past this is refused instead of exhausting the process.
    MAX_BYTES = 64.megabytes

    def initialize(session)
      @session = session
    end

    def call
      raise Unavailable, running_message if session.live? || session.waiting?

      log = session.session_logs.find_by(name: LOG_NAME)
      raise Unavailable, "No terminal log was captured for this session." if log.nil? || log.file.blank?

      if log.file_size.to_i > MAX_BYTES
        raise Unavailable, "The stored log is #{log.file_size.to_i / 1.megabyte} MB, over the #{MAX_BYTES / 1.megabyte} MB " \
                           "this tool returns whole. Read its end with the log tail tool instead."
      end

      text = clean(log.file.open(&:read).to_s)
      Result.new(text: text, line_count: line_count(text), bytesize: text.bytesize)
    end

    private

    attr_reader :session

    def running_message
      "Session #{session.id} has not ended (state #{session.state}). Its log is stored once it has, so there is " \
        "no full log yet. Read its live tail with session_log."
    end

    # Masked before the escape codes go, as LogTail does: stripping them is what
    # joins a split secret back together, and the redactor sees through them.
    def clean(raw)
      text = raw.dup.force_encoding(Encoding::UTF_8).scrub
      SecretRedactor.for_session(session).terminal(text).gsub(LogTail::ANSI_SEQUENCE, "")
    end

    def line_count(text)
      return 0 if text.empty?

      text.count("\n") + (text.end_with?("\n") ? 0 : 1)
    end
  end
end
