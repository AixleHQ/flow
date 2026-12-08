# frozen_string_literal: true

module Cursor
  # Prices past Cursor sessions without usage (Cursor::UsageBackfill), a batch at a time,
  # each batch enqueueing the next, so a worker restart mid-way costs one batch. Enqueued
  # once, by the PriceCursorSessionsWithoutUsage migration.
  class BackfillUsageJob < ApplicationJob
    queue_as :default

    BATCH = 25

    def perform(since, after_id = 0)
      counts = UsageBackfill.new(since: Time.zone.parse(since), after_id: after_id, limit: BATCH).call
      Rails.logger.info("[Cursor::BackfillUsageJob] after ##{after_id}: #{counts.sessions} session(s), #{counts.priced} priced, " \
                        "#{counts.empty} with no billed usage, #{counts.no_credential} without a Cursor login, #{counts.failed} failed")
      self.class.perform_later(since, counts.last_id) if counts.sessions == BATCH
    end
  end
end
