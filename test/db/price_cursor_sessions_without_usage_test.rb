# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261208055147_price_cursor_sessions_without_usage")

class PriceCursorSessionsWithoutUsageTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  test "leaves the pricing to a job that starts after the rollout, from sixty days back" do
    freeze_time do
      migration = PriceCursorSessionsWithoutUsage.new
      migration.suppress_messages { migration.up }

      assert_enqueued_with(job: Cursor::BackfillUsageJob, args: [ 60.days.ago.iso8601 ], at: 15.minutes.from_now)
    end
  end
end
