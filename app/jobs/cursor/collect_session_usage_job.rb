# frozen_string_literal: true

module Cursor
  # Reads a Cursor session's usage once more when the cleanup found none
  # (Agents::CursorCliAdapter#collect_usage). Runs once: what Cursor has not billed by
  # then is left unpriced.
  class CollectSessionUsageJob < ApplicationJob
    queue_as :default

    def perform(session_id)
      session = TerminalSession.find_by(id: session_id)
      return if session.nil? || session.usage_statistic.present?

      AgentCredentialsService.for(session.agent_type).adapter.collect_usage(session, {}, retry_if_missing: false)
    end
  end
end
