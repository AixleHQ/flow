# frozen_string_literal: true

require "test_helper"

module Cursor
  class CollectSessionUsageJobTest < ActiveJob::TestCase
    setup do
      user = create(:user, company: create(:company))
      create(:agent_credential, :cursor_cli, user: user, config_data: { "accessToken" => "session-token" })
      @session = create(:terminal_session, :collected, agent_type: "cursor_cli", user: user,
                                                       metadata: { "conversation_ids" => %w[chat] })
    end

    test "prices a session Cursor had not billed at cleanup, and does not try again" do
      stub_request(:post, "#{Api::DASHBOARD_SERVICE_URL}/GetMe").to_return(status: 200, body: { userId: 500 }.to_json)
      stub_request(:post, "#{Api::DASHBOARD_SERVICE_URL}/GetFilteredUsageEvents").to_return(status: 200, body: {
        usageEventsDisplay: [ { "usageEventId" => "e1", "conversationId" => "chat", "owningUser" => "500",
                                "timestamp" => ((@session.started_at + 1.minute).to_f * 1000).to_i.to_s,
                                "model" => "composer-2.5", "chargedCents" => 2.5 } ],
        totalUsageEventsCount: 1
      }.to_json)

      assert_no_enqueued_jobs(only: CollectSessionUsageJob) { CollectSessionUsageJob.perform_now(@session.id) }

      assert_equal 3, @session.reload.cost_cents
    end

    test "leaves a session that already has its usage" do
      UsageStatistic.create!(terminal_session: @session, source: "cursor_api", cost_cents: 7)

      CollectSessionUsageJob.perform_now(@session.id)

      assert_not_requested :post, %r{api2\.cursor\.sh}
    end
  end
end
