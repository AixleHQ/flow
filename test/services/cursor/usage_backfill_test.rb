# frozen_string_literal: true

require "test_helper"

module Cursor
  class UsageBackfillTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, company: create(:company))
      create(:agent_credential, :cursor_cli, user: @user, config_data: { "accessToken" => "session-token" })
      @start = 3.hours.ago.change(usec: 0)
    end

    test "prices an ended session without usage from its account's events, never one another session holds" do
      priced = session_at(@start, usage_event_ids: %w[held])
      bare = session_at(@start)
      stub_cursor(event("held", @start + 1.minute), event("free", @start + 2.minutes))

      counts = backfill.call

      assert_equal %w[free], bare.reload.usage_statistic.events_data.map { |e| e["usageEventId"] }
      assert_equal %w[held], priced.reload.usage_statistic.events_data.map { |e| e["usageEventId"] }
      assert_equal 1, counts.priced
      assert_equal 1, counts.sessions
    end

    test "gives each event to one session when two of the account's sessions overlap" do
      first = session_at(@start)
      second = session_at(@start + 1.minute)
      stub_cursor(event("shared", @start + 3.minutes))

      counts = backfill.call

      held = [ first, second ].filter_map { |s| s.reload.usage_statistic }
      assert_equal 1, held.size
      assert_equal 1, counts.priced
      assert_equal 1, counts.empty
    end

    test "counts a session whose account has no Cursor login, and leaves running and older sessions out" do
      stranger = create(:user, company: create(:company))
      create(:terminal_session, :collected, agent_type: "cursor_cli", user: stranger, started_at: @start, finished_at: @start + 5.minutes)
      create(:terminal_session, :running, agent_type: "cursor_cli", user: @user)
      session_at(40.days.ago)

      counts = backfill.call

      assert_equal 1, counts.sessions
      assert_equal 1, counts.no_credential
      assert_not_requested :post, %r{api2\.cursor\.sh}
    end

    test "reads one batch after the given session, passing over sessions Cursor billed nothing for" do
      stub_cursor
      first, second, third = Array.new(3) { |i| session_at(@start + i.minutes) }

      counts = backfill(after_id: first.id, limit: 1).call

      assert_equal 1, counts.empty
      assert_equal second.id, counts.last_id
      assert_equal third.id, backfill(after_id: counts.last_id, limit: 1).batch.sole.id
    end

    private

    def backfill(**options) = UsageBackfill.new(since: 30.days.ago, pause: 0, **options)

    def session_at(started_at, usage_event_ids: nil)
      session = create(:terminal_session, :collected, agent_type: "cursor_cli", user: @user, created_at: started_at,
                                                      started_at: started_at, finished_at: started_at + 5.minutes)
      if usage_event_ids
        UsageStatistic.create!(terminal_session: session, source: "cursor_api",
                               events_data: usage_event_ids.map { |id| { "usageEventId" => id } })
      end
      session
    end

    def stub_cursor(*events)
      stub_request(:post, "#{Api::DASHBOARD_SERVICE_URL}/GetMe").to_return(status: 200, body: { userId: 500 }.to_json)
      stub_request(:post, "#{Api::DASHBOARD_SERVICE_URL}/GetFilteredUsageEvents")
        .to_return(status: 200, body: { usageEventsDisplay: events, totalUsageEventsCount: events.size }.to_json)
    end

    def event(id, at)
      { "usageEventId" => id, "conversationId" => "chat-#{id}", "owningUser" => "500", "model" => "composer-2.5",
        "timestamp" => (at.to_f * 1000).to_i.to_s, "chargedCents" => 2.0 }
    end
  end
end
