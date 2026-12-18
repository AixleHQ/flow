# frozen_string_literal: true

require "test_helper"

class TriggerEventTest < ActiveSupport::TestCase
  test "relay backoff doubles from a minute and stops growing at an hour" do
    assert_equal [ 1, 2, 4, 32, 60, 60 ].map(&:minutes), [ 1, 2, 3, 6, 7, 29 ].map { |n| TriggerEvent.relay_backoff(n) }
  end

  test "the relay gives up on an event about a day after its first failure" do
    waits = (1...TriggerEvent::RELAY_MAX_ATTEMPTS).sum { |n| TriggerEvent.relay_backoff(n) }

    assert_in_delta 24.hours, waits, 15.minutes
  end

  test "the relay takes events past the grace window and any live claim or backoff, those that never failed first" do
    freeze_time do
      fresh = create(:trigger_event, relay_state: "pending")
      unclaimed = create(:trigger_event, relay_state: "pending", created_at: 3.minutes.ago)
      claimed = create(:trigger_event, relay_state: "dispatching", created_at: 1.hour.ago, relay_claimed_at: 1.minute.ago)
      claim_over = create(:trigger_event, relay_state: "dispatching", created_at: 1.hour.ago,
                                          relay_claimed_at: TriggerEvent::RELAY_LEASE.ago)
      retry_due = create(:trigger_event, relay_state: "pending", created_at: 1.hour.ago, relay_attempts: 1,
                                         next_attempt_at: 1.minute.ago)
      backing_off = create(:trigger_event, relay_state: "pending", created_at: 1.hour.ago, relay_attempts: 2,
                                           next_attempt_at: 1.minute.from_now)
      create(:trigger_event, relay_state: "dispatched", created_at: 1.hour.ago)

      assert_equal [ unclaimed, claim_over, retry_due ], TriggerEvent.stuck_for_relay.to_a
      assert_empty TriggerEvent.stuck_for_relay.where(id: [ fresh, claimed, backing_off ])
      assert_includes TriggerEvent.stuck_for_relay(2.minutes.from_now).to_a, backing_off
    end
  end
end
