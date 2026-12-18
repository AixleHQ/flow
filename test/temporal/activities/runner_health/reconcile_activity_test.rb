# frozen_string_literal: true

require "test_helper"

class Activities::RunnerHealth::ReconcileActivityTest < ActiveSupport::TestCase
  test "reconciles the environments the platform made and answers the counts" do
    result = run_activity(Activities::RunnerHealth::ReconcileActivity)

    assert_equal({ retired: 0, timed_out: 0, failed: 0, retried: 0, swept: 0, errors: 0,
                   extended: 0, deadline_refused: 0, deadline_unreachable: 0 }, result.symbolize_keys)
  end
end
