# frozen_string_literal: true

# Prices again, from their stored transcripts, the Kiro sessions the account's credit
# counter priced (Agents::KiroCliAdapter#collect_usage). The counter books every session
# on the account, so those figures run several times too high wherever agents share a
# Kiro login. A session with no transcript that records a cost keeps what it has.
#
# Batches by usage-statistic id, each queueing the next, so the reads never hold a worker
# for long. Safe to run again: a repriced session is no longer selected.
class KiroCreditsRepricingJob < ApplicationJob
  queue_as :default

  BATCH_SIZE = 100
  COUNTER_PRICED = [ { source: "get_usage_limits_delta" } ].to_json
  TRANSCRIPTS = "sess\\_%.messages.jsonl"

  def perform(after_id = 0, batch_size = BATCH_SIZE)
    stats = UsageStatistic.joins(:terminal_session)
                          .where(terminal_sessions: { agent_type: "kiro_cli" })
                          .where("usage_statistics.id > ?", after_id)
                          .where("usage_statistics.events_data @> ?::jsonb", COUNTER_PRICED)
                          .includes(:terminal_session)
                          .order(:id).limit(batch_size).to_a

    repriced = stats.count { |stat| reprice(stat.terminal_session) }
    Rails.logger.info("[KiroCreditsRepricingJob] after #{after_id}: repriced #{repriced} of #{stats.size}")

    self.class.perform_later(stats.last.id, batch_size) if stats.size == batch_size
  end

  private

  def reprice(session)
    artifacts = session.session_logs.where("name LIKE ?", TRANSCRIPTS).to_h do |log|
      [ "logs/#{log.name}", Sessions::LogSource.new(log.file, size: log.file_size) ]
    end
    return false if artifacts.empty?
    return false unless adapter.reprice_from_transcripts(session, artifacts)

    session.sync_usage
    true
  rescue StandardError => e
    Rails.logger.error("[KiroCreditsRepricingJob] session #{session.id}: #{e.class}: #{e.message}")
    false
  end

  def adapter
    @adapter ||= AgentCredentialsService.for("kiro_cli").adapter
  end
end
