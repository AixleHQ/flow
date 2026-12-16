# frozen_string_literal: true

require "test_helper"

class Activities::Tenants::MarkAbandonedTrialsActivityTest < ActiveSupport::TestCase
  setup do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    @abandoned = travel_to(100.days.ago) { create(:company, :billing_blocked, billing_block_reason: "allowance") }
  end

  test "only counts the abandoned trials while marking is off" do
    Settings.stubs(:abandoned_trials).returns(Hashie::Mash.new(mark: false))

    result = run_activity(Activities::Tenants::MarkAbandonedTrialsActivity)

    assert_equal({ marked: 0, would_mark: 1 }, result.symbolize_keys)
    assert_equal "active", @abandoned.reload.state
  end

  test "marks them for deletion once marking is on" do
    Settings.stubs(:abandoned_trials).returns(Hashie::Mash.new(mark: true))

    result = run_activity(Activities::Tenants::MarkAbandonedTrialsActivity)

    assert_equal({ marked: 1, would_mark: 0 }, result.symbolize_keys)
    assert_equal "pending_deletion", @abandoned.reload.state
  end
end
