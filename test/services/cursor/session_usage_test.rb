# frozen_string_literal: true

require "test_helper"

module Cursor
  class SessionUsageTest < ActiveSupport::TestCase
    EVENTS_URL = "#{Api::DASHBOARD_SERVICE_URL}/GetFilteredUsageEvents".freeze

    setup do
      @from = Time.utc(2026, 12, 1, 10, 0, 0)
      @to = Time.utc(2026, 12, 1, 10, 5, 0)
    end

    test "keeps the events of the session's chats, a subagent's included, from the token's own account" do
      stub_me(user_id: 500, team_id: 77)
      stub_events([
        event("e1", at: @from + 30, conversation: "parent", owner: 500),
        event("e2", at: @from + 40, conversation: "subagent", owner: 500),
        event("e3", at: @from + 50, conversation: "another-chat", owner: 500),
        event("e4", at: @from + 60, conversation: "parent", owner: 600),
        event("e5", at: @to + 10.minutes, conversation: "parent", owner: 500)
      ], team_id: 77)

      result = usage(conversation_ids: %w[parent subagent])

      assert_equal %w[e1 e2], result.events.map { |e| e["usageEventId"] }
      assert_equal "conversation", result.matched_by
      assert_equal 5, result.fetched
      assert_equal 77, result.team_id
    end

    test "without the session's chats it takes the account's events within the session's time" do
      stub_me(user_id: 500)
      stub_events([
        event("e1", at: @from + 30, conversation: "a", owner: 500),
        event("e2", at: @from - 5.minutes, conversation: "b", owner: 500)
      ])

      result = usage(conversation_ids: [])

      assert_equal %w[e1], result.events.map { |e| e["usageEventId"] }
      assert_equal "time", result.matched_by
    end

    test "reads every page until Cursor's total is reached" do
      stub_me(user_id: 500)
      first = Array.new(SessionUsage::PAGE_SIZE) { |i| event("p1-#{i}", at: @from + 1, conversation: "c", owner: 500) }
      stub_events(first, page: 1, total: SessionUsage::PAGE_SIZE + 1)
      stub_events([ event("p2-0", at: @from + 2, conversation: "c", owner: 500) ], page: 2, total: SessionUsage::PAGE_SIZE + 1)

      assert_equal SessionUsage::PAGE_SIZE + 1, usage(conversation_ids: %w[c]).events.size
    end

    test "reads the account's own usage when the team refuses it" do
      stub_me(user_id: 500, team_id: 77)
      stub_request(:post, EVENTS_URL).with { |r| JSON.parse(r.body)["teamId"] == 77 }
                                     .to_return(status: 401, body: { code: "unauthenticated" }.to_json)
      stub_events([ event("e1", at: @from + 30, conversation: "c", owner: 500) ])

      assert_equal %w[e1], usage(conversation_ids: %w[c]).events.map { |e| e["usageEventId"] }
    end

    test "counts an event once and leaves the ones another session holds" do
      stub_me(user_id: 500)
      stub_events([
        event("e1", at: @from + 30, conversation: "c", owner: 500),
        event("e1", at: @from + 30, conversation: "c", owner: 500),
        event("e2", at: @from + 31, conversation: "c", owner: 500)
      ])

      result = usage(conversation_ids: %w[c], exclude_event_ids: %w[e2])

      assert_equal %w[e1], result.events.map { |e| e["usageEventId"] }
    end

    private

    def usage(**options)
      SessionUsage.new(access_token: "tok", from: @from, to: @to, **options).call
    end

    def stub_me(user_id:, team_id: nil)
      stub_request(:post, "#{Api::DASHBOARD_SERVICE_URL}/GetMe")
        .to_return(status: 200, body: { userId: user_id, teamId: team_id }.compact.to_json)
    end

    def stub_events(events, team_id: nil, page: 1, total: events.size)
      stub_request(:post, EVENTS_URL)
        .with { |r| (body = JSON.parse(r.body))["page"] == page && body["teamId"] == team_id }
        .to_return(status: 200, body: { usageEventsDisplay: events, totalUsageEventsCount: total }.to_json)
    end

    def event(id, at:, conversation:, owner:)
      { "usageEventId" => id, "timestamp" => (at.to_f * 1000).to_i.to_s, "conversationId" => conversation,
        "owningUser" => owner.to_s, "model" => "composer-2.5", "chargedCents" => 1.25,
        "tokenUsage" => { "inputTokens" => 10, "outputTokens" => 5, "totalCents" => 1.0 } }
    end
  end
end
