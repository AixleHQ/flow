# frozen_string_literal: true

module PersonalTools
  class GetSessionLogFull < Base
    DOWNLOAD_EXPIRES_IN = 15.minutes
    EXPORT_PREFIX = "session-log-exports"

    tool do
      display_name "Get Session Log (Full)"
      description "Return the whole stored terminal log of a finished session, with ANSI escape sequences " \
                  "stripped, as a download_url valid for #{DOWNLOAD_EXPIRES_IN.in_minutes.to_i} minutes: " \
                  "fetch it with `curl -sS -o session.log '<download_url>'` and search it locally. The " \
                  "answer carries the size in bytes and the line count, not the text. A session that " \
                  "is still running has no stored log yet: use get_session_log for its live tail. " \
                  "list_sessions gives you the id."
      audience :user
      tags :sessions
      read_only
      returns session_id: :integer, state: :string, project_id: :integer?, bytes: :integer, lines: :integer,
              download_url: :string, download_expires_in_seconds: :integer
      param :session_id, type: :integer, description: "Session id, from list_sessions.", required: true
    end

    def execute
      session = find_session!
      log = ::Sessions::FullLog.new(session).call
      export = Shrine.upload(StringIO.new(log.text), :cache,
                             location: "#{EXPORT_PREFIX}/#{session.id}/#{SecureRandom.hex(16)}.log",
                             metadata: false)

      success({ session_id: session.id, state: session.state, project_id: session.project_id,
                bytes: log.bytesize, lines: log.line_count,
                download_url: export.url(expires_in: DOWNLOAD_EXPIRES_IN.to_i,
                                         response_content_disposition: ContentDisposition.attachment("session-#{session.id}.log")),
                download_expires_in_seconds: DOWNLOAD_EXPIRES_IN.to_i })
    rescue ::Sessions::FullLog::Unavailable => e
      error(e.message)
    end
  end
end
