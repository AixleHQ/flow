# frozen_string_literal: true

require "test_helper"

class Activities::Tenants::MarkAbandonedTrialsActivityTest < ActiveSupport::TestCase
  test "marks the abandoned trials for deletion" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    abandoned = travel_to(100.days.ago) { create(:company, :billing_blocked, billing_block_reason: "allowance") }

    result = run_activity(Activities::Tenants::MarkAbandonedTrialsActivity)

    assert_equal({ marked: 1 }, result.symbolize_keys)
    assert_equal "pending_deletion", abandoned.reload.state
  end
end
