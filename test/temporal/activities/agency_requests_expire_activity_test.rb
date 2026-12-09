# frozen_string_literal: true

require "test_helper"

class Activities::AgencyRequests::ExpireActivityTest < ActiveSupport::TestCase
  test "drops the requests nobody answered in time and leaves the rest" do
    agency = create(:agency)
    stale = create(:agency_client_request, agency: agency, expires_at: 1.minute.ago)
    fresh = create(:agency_client_request, agency: agency)
    waiting = create(:agency_client_request, agency: agency, state: "awaiting_approval", expires_at: 1.minute.ago)

    result = run_activity(Activities::AgencyRequests::ExpireActivity)

    assert_equal 1, result.symbolize_keys[:expired_count].to_i
    assert_equal %w[expired pending awaiting_approval], [ stale, fresh, waiting ].map { |r| r.reload.state }
  end
end
