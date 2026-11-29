# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261129143329_reprice_kiro_sessions_from_transcripts")

class RepriceKiroSessionsFromTranscriptsTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  test "queues the repricing once the rollout is through when the counter priced a session" do
    session = create(:terminal_session, user: create(:user, company: create(:company)), agent_type: "kiro_cli")
    UsageStatistic.create!(terminal_session: session, source: "kiro_credits",
                           events_data: [ { "source" => "get_usage_limits_delta", "creditsUsed" => 4.2 } ])

    freeze_time do
      run_migration

      assert_enqueued_with(job: KiroCreditsRepricingJob, at: 15.minutes.from_now)
    end
  end

  test "queues nothing when no session was priced from the counter" do
    run_migration

    assert_no_enqueued_jobs(only: KiroCreditsRepricingJob)
  end

  private

  def run_migration
    migration = RepriceKiroSessionsFromTranscripts.new
    migration.suppress_messages { migration.up }
  end
end
