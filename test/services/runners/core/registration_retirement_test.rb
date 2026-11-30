# frozen_string_literal: true

require "test_helper"

# A runner's Revoke and Delete (docs/design/agent-runtimes/runner-layers.md §7.3, §7.4,
# §9.2): one transaction retires the runner and revokes its credentials, then each
# session and environment of it ends in its own. `finish_pending_retirements!`, run by
# the schedule of the abandoned-session sweep, finishes the second step after a crash
# between the two, and on its first run acts on the environments that rows from before
# this code left under a retired runner.
class Runners::Core::RegistrationRetirementTest < ActiveSupport::TestCase
  Registration = Runners::Core::Registration

  setup do
    @runner = create(:runner, :manual, name: "Build farm")
    @machine = create(:runner_environment, runner: @runner, display_name: "build-01", last_heartbeat_at: Time.current)
    @pair = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@machine)
  end

  test "revoke_runner! retires the runner, revokes its credentials, ends its live session and every machine" do
    session = create(:runner_session, environment: @machine, runner_environment: nil)
    Runners::Core::Allocation.acquire!(session)

    Registration.revoke_runner!(@runner)

    assert @runner.reload.revoked?
    assert_empty RunnerCredential.where(runner: @runner).unrevoked
    assert_equal [ "gone", "revoked", nil ], [ @machine.reload.state, @machine.state_reason, @machine.current_session_id ]
    assert_equal "failed", session.reload.state
  end

  test "delete_runner! is a soft delete that revokes in the same write, and ends the rest as a Revoke does" do
    Registration.delete_runner!(@runner)

    @runner.reload
    assert @runner.deleted?
    assert @runner.revoked?, "a deleted runner is revoked in the data, not only in reads"
    assert_equal "gone", @machine.reload.state
  end

  test "a revoke that stopped after its first step is finished by finish_pending_retirements!" do
    session = create(:runner_session, environment: @machine, runner_environment: nil)
    Runners::Core::Allocation.acquire!(session)
    put_session_in_state!(session, "ready")
    Registration.stubs(:end_runner_work!).raises(RuntimeError, "the process died")
    assert_raises(RuntimeError) { Registration.revoke_runner!(@runner) }
    Registration.unstub(:end_runner_work!)
    assert @runner.reload.revoked?
    assert_equal [ "registered", session.id ], [ @machine.reload.state, @machine.current_session_id ], "the second step never ran"

    assert_equal 1, Registration.finish_pending_retirements!

    assert_equal [ "gone", nil ], [ @machine.reload.state, @machine.current_session_id ]
    assert_equal "failed", session.reload.state
    assert_equal "Runner \"Build farm\" was revoked, so the session running on it ended.", session.error_message
    assert_equal 0, Registration.finish_pending_retirements!, "idempotent: nothing is left to finish"
  end

  # The first run on rows that exist already: before this code, a runner's Revoke left
  # its `manual` machines `registered` or `failed` (only their credentials were revoked).
  test "on its first run it ends the machines a runner revoked before this code left registered or failed" do
    failed = create(:runner_environment, runner: @runner, display_name: "build-02")
    Runners::Adapters::Manual.new.fail!(failed, "env.reset failed")
    @runner.update_columns(status: "revoked", revoked_at: 1.day.ago)
    RunnerCredential.where(runner: @runner).update_all(revoked_at: 1.day.ago)
    live = create(:runner, :manual)
    untouched = create(:runner_environment, runner: live)

    assert_equal 1, Registration.finish_pending_retirements!

    assert_equal %w[gone gone], [ @machine.reload.state, failed.reload.state ]
    assert_equal %w[revoked revoked], [ @machine.state_reason, failed.state_reason ]
    assert_equal "registered", untouched.reload.state, "a live runner's machines are left alone"
  end

  test "an environment being torn down is left to its type's reconciler" do
    adapter = with_fake_provisioned_adapter
    coder = create(:runner, :coder)
    tearing = create(:runner_environment, :allocated, runner: coder, state: "tearing_down")
    coder.update_columns(status: "revoked")

    assert_equal 0, Registration.finish_pending_retirements!
    assert_equal "tearing_down", tearing.reload.state
    assert_empty adapter.calls
  end

  test "a retirement runs no step inside a caller's transaction" do
    RunnerEnvironment.transaction do
      assert_raises(Runners::Errors::InTransaction) { Registration.revoke_runner!(@runner) }
    end

    assert_not @runner.reload.revoked?
  end
end
