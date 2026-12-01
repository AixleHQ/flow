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

  test "waiting_for_launch? is true for the waits a launch names and false for the others" do
    %w[namespace_quota cluster_capacity runner_capacity runner_provisioning].each do |reason|
      assert SessionAdmission.new(wait_reason: reason).waiting_for_launch?, reason
    end
    assert_not SessionAdmission.new(wait_reason: "concurrency_limit").waiting_for_launch?
    assert_not SessionAdmission.new(wait_reason: nil).waiting_for_launch?
  end

  test "clear_wait_error drops the message of a launch wait and keeps the wait reason" do
    admission = SessionAdmission.new(wait_reason: "runner_capacity", last_error: "Waiting for a free machine")

    admission.clear_wait_error

    assert_nil admission.last_error
    assert_equal "runner_capacity", admission.wait_reason
  end

  test "clear_wait_error keeps a last_error that no launch wait wrote" do
    admission = SessionAdmission.new(wait_reason: "concurrency_limit", last_error: "Could not reach the launcher")

    admission.clear_wait_error

    assert_equal "Could not reach the launcher", admission.last_error
  end
end
