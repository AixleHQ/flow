# frozen_string_literal: true

module Boards
  # What the release is measured by (docs/design/multi-boards.md, telemetry):
  # a "board required" or "column required" refusal is logged with its tool and
  # caller, and the same caller's next call of that tool within five minutes is
  # logged with its outcome, so a self-fixing error can be told from one that
  # fails twice.
  module Telemetry
    RETRY_WINDOW = 5.minutes
    COUNTED_CODES = %w[board_required column_required].freeze

    module_function

    def tag!
      Sentry.set_tags(area: "boards") if defined?(Sentry)
    end

    def refused(error, project:, tool:, caller_id:)
      tag!
      return unless COUNTED_CODES.include?(error.code)

      Rails.logger.info({ event: error.code, project_id: project.id, tool: tool, caller_id: caller_id }.to_json)
      Rails.cache.write(retry_key(tool, caller_id), error.code, expires_in: RETRY_WINDOW) if tool && caller_id
    end

    # Wraps one tool call ({exit_code:, ...} result). A call that follows a
    # counted refusal of the same tool by the same caller is logged as its
    # retry, with the outcome.
    def track(tool:, caller_id:)
      code = tool.to_s.include?("board") && caller_id ? Rails.cache.read(retry_key(tool, caller_id)) : nil
      result = nil
      begin
        result = yield
      ensure
        retried(code, tool, caller_id, result) if code
      end
    end

    def retried(code, tool, caller_id, result)
      ok = result.is_a?(Hash) && (result[:exit_code] || result["exit_code"]).to_i.zero?
      Rails.cache.delete(retry_key(tool, caller_id)) if ok
      Rails.logger.info({ event: "#{code}_retry", tool: tool, caller_id: caller_id, outcome: ok ? "ok" : "error" }.to_json)
    end

    def retry_key(tool, caller_id) = "boards/refused/#{caller_id}/#{tool}"

    def board_created(board, source:)
      Analytics.track("board_created", company: board.project.company, project: board.project,
                                       props: { "source" => source.to_s })
    end
  end
end
