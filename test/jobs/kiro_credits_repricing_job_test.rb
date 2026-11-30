# frozen_string_literal: true

require "test_helper"

class KiroCreditsRepricingJobTest < ActiveJob::TestCase
  test "a session the account counter priced takes what its transcript recorded" do
    session = counter_priced_session(credits: 120.0)
    stored_log(session, "sess_abc.messages.jsonl", credit_split_line(main: 3.2, auxiliary: 0.0063))
    stored_log(session, "http.log", "{}")

    KiroCreditsRepricingJob.perform_now

    stat = session.reload.usage_statistic
    event = stat.events_data.sole
    assert_equal "transcript_credit_split", event["source"]
    assert_in_delta 3.2063, event["creditsUsed"]
    assert_equal "KIRO POWER", event["plan"]
    assert_equal [ "claude-sonnet-5.5" ], stat.models
    assert_equal stat.cost_cents, session.cost_cents
  end

  test "a session without a priced transcript keeps the counter's figure" do
    session = counter_priced_session(credits: 12.5)
    stored_log(session, "sess_abc.messages.jsonl", { "payload" => { "type" => "agent_note" } }.to_json)

    KiroCreditsRepricingJob.perform_now

    assert_equal "get_usage_limits_delta", session.reload.usage_statistic.events_data.sole["source"]
  end

  test "a full batch queues the next one after its last row" do
    sessions = Array.new(2) { counter_priced_session(credits: 1.0) }

    KiroCreditsRepricingJob.perform_now(0, 1)

    assert_enqueued_with(job: KiroCreditsRepricingJob, args: [ sessions.first.usage_statistic.id, 1 ])
  end

  private

  def counter_priced_session(credits:)
    user = create(:user, company: create(:company))
    session = create(:terminal_session, user: user, agent_type: "kiro_cli", requested_model: "claude-sonnet-5.5")
    UsageStatistic.create!(terminal_session: session, source: "kiro_credits", models: [ "claude-sonnet-5.5" ],
                           cost_cents: (credits * 25).ceil, total_cents_precise: credits * 25, events_count: 1,
                           events_data: [ { "creditsUsed" => credits, "planLimitCredits" => 10_000.0,
                                            "plan" => "KIRO POWER", "source" => "get_usage_limits_delta" } ])
    session.sync_usage
    session
  end

  def stored_log(session, name, content)
    create(:session_log, terminal_session: session, name: name, file_size: content.bytesize,
                         file: SessionLogUploader.upload(StringIO.new(content), :store))
  end

  def credit_split_line(main:, auxiliary: 0)
    { "timestamp" => "2026-11-27T13:56:47.896Z",
      "payload" => { "type" => "session_metadata", "key" => "creditSplit",
                     "value" => { "main" => main, "delegated" => 0, "auxiliary" => auxiliary } } }.to_json
  end
end
