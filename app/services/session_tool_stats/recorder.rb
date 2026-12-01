# frozen_string_literal: true

module SessionToolStats
  # Counts the platform tool calls a session makes, for the task Analytics tab
  # (docs/design/session-tool-usage-analytics.md).
  #
  # The write is one incrementing upsert that reads nothing back, as in
  # UsageStatistics::Accumulator: PostgreSQL serialises concurrent calls on the unique
  # index, and no growing value is read, changed and written back. No transaction wraps it.
  #
  # Best effort: a failed write is logged and swallowed, and never changes the result of
  # the tool call being counted. Only the tool name, counts and time are stored, never an
  # argument or a result.
  class Recorder
    OUTCOMES = %i[succeeded failed].freeze

    # Runs the block, records one call of `tool_name` and returns the block's value. The
    # call is `failed` when the block raises (the exception is re-raised) or when the
    # result is a hash with a non-zero `exit_code`.
    def self.track(terminal_session:, tool_name:)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      outcome = :failed
      begin
        result = yield
        outcome = failed_result?(result) ? :failed : :succeeded
        result
      ensure
        record(terminal_session: terminal_session, tool_name: tool_name, outcome: outcome,
               duration_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round)
      end
    end

    def self.failed_result?(result)
      result.is_a?(Hash) && result[:exit_code] != 0
    end
    private_class_method :failed_result?

    def self.record(terminal_session:, tool_name:, outcome:, duration_ms:)
      new(terminal_session: terminal_session, tool_name: tool_name, outcome: outcome, duration_ms: duration_ms).record
    end

    def initialize(terminal_session:, tool_name:, outcome:, duration_ms:)
      raise ArgumentError, "unknown outcome #{outcome.inspect}" unless OUTCOMES.include?(outcome)

      @terminal_session = terminal_session
      @tool_name = tool_name.to_s
      @outcome = outcome
      @duration_ms = [ duration_ms.to_i, 0 ].max
    end

    # Returns :ok, or :failed when the write raised.
    def record
      connection = SessionToolStat.connection
      connection.exec_update(upsert_sql, "SessionToolStats::Recorder Upsert")
      # Raw DML does not invalidate the query cache the way a model write does.
      connection.clear_query_cache
      :ok
    rescue StandardError => e
      Rails.logger.warn("[SessionToolStats] #{e.class}: #{e.message}")
      :failed
    end

    private

    # step_run_id is stamped on insert and left alone on conflict: a retried or restored
    # step gets a new session, so it is not derived from the session at read time.
    def upsert_sql
      ActiveRecord::Base.sanitize_sql_array([ <<~SQL.squish, binds ])
        INSERT INTO session_tool_stats (
          terminal_session_id, step_run_id, source, tool_name,
          calls, failures, duration_ms,
          first_called_at, last_called_at, created_at, updated_at
        ) VALUES (
          :terminal_session_id, :step_run_id, 'platform', :tool_name,
          1, :failures, :duration_ms,
          CAST(:now AS timestamp), CAST(:now AS timestamp), CAST(:now AS timestamp), CAST(:now AS timestamp)
        )
        ON CONFLICT (terminal_session_id, source, tool_name) DO UPDATE SET
          calls = session_tool_stats.calls + 1,
          failures = session_tool_stats.failures + EXCLUDED.failures,
          duration_ms = session_tool_stats.duration_ms + EXCLUDED.duration_ms,
          last_called_at = EXCLUDED.last_called_at,
          updated_at = EXCLUDED.updated_at
      SQL
    end

    def binds
      {
        terminal_session_id: @terminal_session.id,
        step_run_id: @terminal_session.owning_step_run&.id,
        tool_name: @tool_name,
        failures: @outcome == :failed ? 1 : 0,
        duration_ms: @duration_ms,
        now: Time.current.utc
      }
    end
  end
end
