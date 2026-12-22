# frozen_string_literal: true

require "test_helper"

module Pages
  class ExpiryTest < ActiveSupport::TestCase
    NOW = Time.utc(2026, 3, 10, 12)

    test "a day lasts to its end in UTC, a time keeps its offset, and never is no expiry" do
      assert_equal Time.utc(2026, 3, 15).end_of_day, Expiry.parse("2026-03-15", now: NOW)
      assert_equal Time.utc(2026, 3, 10).end_of_day, Expiry.parse("2026-03-10", now: NOW)
      assert_equal Time.utc(2026, 3, 15, 15, 59, 59), Expiry.parse("2026-03-15T23:59:59+08:00", now: NOW)
      assert_nil Expiry.parse("never", now: NOW)
    end

    test "a past time and anything that is not a date are refused" do
      assert_match(/must be in the future/, assert_raises(Expiry::Invalid) { Expiry.parse("2026-03-09", now: NOW) }.message)
      [ "next week", "2026-02-31", "30" ].each do |value|
        assert_match(/must be a day/, assert_raises(Expiry::Invalid, value) { Expiry.parse(value, now: NOW) }.message)
      end
    end

    test "a call without a value sets nothing, so a blank one never makes a page permanent" do
      assert_empty Expiry.attrs({})
      assert_empty Expiry.attrs({ expires_at: nil })
      assert_empty Expiry.attrs({ expires_at: "" })
      assert_equal({ expires_at: nil }, Expiry.attrs({ expires_at: "never" }))
    end
  end
end
