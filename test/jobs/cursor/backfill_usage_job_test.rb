# frozen_string_literal: true

require "test_helper"

module Cursor
  class BackfillUsageJobTest < ActiveJob::TestCase
    setup do
      @user = create(:user, company: create(:company))
      @since = 30.days.ago.iso8601
    end

    test "hands the next batch on from the last session it read while batches come full" do
      sessions = create_list(:terminal_session, BackfillUsageJob::BATCH + 1, :collected, agent_type: "cursor_cli", user: @user)

      BackfillUsageJob.perform_now(@since)

      assert_enqueued_with(job: BackfillUsageJob, args: [ @since, sessions[BackfillUsageJob::BATCH - 1].id ])
    end

    test "stops when a batch comes short" do
      create(:terminal_session, :collected, agent_type: "cursor_cli", user: @user)

      assert_no_enqueued_jobs(only: BackfillUsageJob) { BackfillUsageJob.perform_now(@since) }
    end
  end
end
