# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261208044118_reprice_cursor_sessions_at_their_billed_cost")

class RepriceCursorSessionsAtTheirBilledCostTest < ActiveSupport::TestCase
  def migrate
    migration = RepriceCursorSessionsAtTheirBilledCost.new
    migration.suppress_messages { migration.up }
  end

  def session_with_usage(agent_type:, source:, events:, cents:)
    session = create(:terminal_session, :collected, agent_type: agent_type, user: create(:user), cost_cents: cents.ceil)
    UsageStatistic.create!(terminal_session: session, source: source, events_data: events,
                           events_count: events.size, total_cents_precise: cents, cost_cents: cents.ceil)
    session
  end

  test "a Cursor session is priced at what Cursor charged for each event, on the statistic and the session" do
    events = [
      { "tokenUsage" => { "inputTokens" => 40, "totalCents" => 12.5 }, "cursorTokenFee" => 3.25,
        "chargedCents" => 15.75 },
      { "tokenUsage" => { "inputTokens" => 20, "totalCents" => 4.4 } },
      { "tokenUsage" => { "inputTokens" => 30, "totalCents" => 9.0 }, "chargedCents" => 6.0 },
      { "isTokenBasedCall" => false, "chargedCents" => 0 }
    ]
    session = session_with_usage(agent_type: "cursor_cli", source: "cursor_api", events: events, cents: 25.9)

    migrate
    migrate

    stat = session.usage_statistic.reload
    assert_equal BigDecimal("26.15"), stat.total_cents_precise
    assert_equal 27, stat.cost_cents
    assert_equal 27, session.reload.cost_cents
    assert_equal events, stat.events_data
  end

  test "another runtime's session keeps its cost" do
    events = [ { "tokenUsage" => { "totalCents" => 2.0 }, "chargedCents" => 9.0 } ]
    session = session_with_usage(agent_type: "claude_code", source: "otlp", events: events, cents: 2.0)

    migrate

    assert_equal BigDecimal("2.0"), session.usage_statistic.reload.total_cents_precise
    assert_equal 2, session.reload.cost_cents
  end
end
