# frozen_string_literal: true

require "test_helper"

class SessionAdmissionTest < ActiveSupport::TestCase
  test "stop_waiting clears the wait reason and the message a wait wrote, for a hosted wait too" do
    %w[namespace_quota cluster_capacity runner_capacity runner_provisioning].each do |reason|
      admission = SessionAdmission.new(wait_reason: reason, last_error: "Waiting for capacity")

      admission.stop_waiting

      assert_nil admission.wait_reason, reason
      assert_nil admission.last_error, reason
    end
  end

  test "stop_waiting keeps a last_error that no wait wrote" do
    admission = SessionAdmission.new(wait_reason: "concurrency_limit", last_error: "Could not reach the launcher")

    admission.stop_waiting

    assert_nil admission.wait_reason
    assert_equal "Could not reach the launcher", admission.last_error
  end
end
