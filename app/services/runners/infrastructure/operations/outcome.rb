# frozen_string_literal: true

module Runners
  module Infrastructure
    module Operations
      # One op's outcome. `uploaded` holds the bytes of each upload the result
      # named, by output name, and `upload_errors` why an upload it named could
      # not be read (Gateway::ResultUploads).
      Outcome = Data.define(:op, :state, :result, :uploaded, :upload_errors) do
        def initialize(op:, state:, result:, uploaded: {}, upload_errors: {}) = super

        # "<class>: <message>" of an op result that carries an error.
        def self.failure_text(result)
          error = result&.dig("error") || {}
          [ error["class"], error["message"] ].compact_blank.join(": ").presence || "no reason given"
        end

        # The outcome of an op that was never sent: the session holds no machine.
        def self.no_session_container(op)
          new(op: op, state: "failed",
              result: { "error" => { "class" => "no_session_container", "message" => "the session holds no runner machine" } })
        end

        def ok? = state == "completed"
        def expired? = state == "expired"
        def error_class = expired? ? "expired" : result&.dig("error", "class")
        def data = result&.fetch("data", nil) || {}

        def message
          return "#{op} expired: the runner did not answer before its deadline" if expired?

          "#{op} failed: #{error_class}: #{result&.dig('error', 'message')}"
        end
      end
    end
  end
end
