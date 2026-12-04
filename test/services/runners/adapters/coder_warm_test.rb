# frozen_string_literal: true

require "test_helper"

# Runners::Adapters::Coder under `reuse` and `reset` (docs/design/agent-runtimes/runner-coder.md §18):
# the environment is cleaned after a session and becomes idle with no hold, and the escalation
# ends in a retired environment. FakeHostRunner answers the ops.
class Runners::Adapters::CoderWarmTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @integration = create(:integration, :coder, :active, company: @company, connected_by: @user)
    @runner = create(:runner, :coder, company: @company, created_by: @user, integration: @integration, reuse_policy: :reuse,
                                      max_environments: 3)
    @environment = create(:runner_environment, :allocated, runner: @runner, state: "idle", last_heartbeat_at: Time.current,
                                                           external_id: "pool-1")
    @session = create(:runner_session, environment: @environment, runner_environment: nil)
    @environment.update!(current_session: @session)
    @host_runner = ContainerRuntime::FakeHostRunner.new(@environment)
    @adapter = Runners::Adapters::Coder.new
  end

  teardown do
    @host_runner.stop
  end

  test "under reuse, the environment is scrubbed and becomes idle with no hold, its workspace kept" do
    release

    assert_equal %w[env.scrub], @host_runner.ops
    assert_warm
  end

  test "under reset, the environment is reset and becomes idle with no hold" do
    @runner.update!(reuse_policy: :reset)

    release

    assert_equal %w[env.reset], @host_runner.ops
    assert_warm
  end

  test "a failed session is reset whatever the policy" do
    release(failed: true)

    assert_equal %w[env.reset], @host_runner.ops
    assert_warm
  end

  test "a failed scrub is followed by a reset, and the environment stays warm" do
    @host_runner.answer_with("env.scrub", "status" => "error", "error" => { "class" => "scrub_failed", "message" => "no" })

    release

    assert_equal %w[env.scrub env.reset], @host_runner.ops
    assert_warm
  end

  test "a failed reset retires the environment with the reason: the workspace is to be deleted" do
    @host_runner.answer_with("env.reset", "status" => "error", "error" => { "class" => "reset_failed", "message" => "volume in use" })
    @runner.update!(reuse_policy: :reset)

    release

    assert_equal "tearing_down", @environment.state
    assert_nil @environment.current_session_id
    assert_includes @environment.state_reason, "failed to reset after session #{@session.id}"
  end

  test "an environment that is not heard when the session ends is retired, with no op sent" do
    @environment.update!(last_heartbeat_at: 10.minutes.ago)

    release

    assert_empty @host_runner.ops
    assert_equal "tearing_down", @environment.state
    assert_equal "#{@environment.key} was not heard when session #{@session.id} ended", @environment.state_reason
  end

  test "under fresh, the environment begins its teardown and nothing is cleaned" do
    @runner.update!(reuse_policy: :fresh)

    release

    assert_empty @host_runner.ops
    assert_equal "tearing_down", @environment.state
  end

  test "the policy is read at the release: a change made while the session ran applies" do
    @runner.update_columns(reuse_policy: "reset")

    release

    assert_equal %w[env.reset], @host_runner.ops
  end

  test "an abandoned session's heard environment is reset and freed by the sweep, an unheard one is retired" do
    @session.update_columns(state: "finished")
    TerminalSession.stubs(:cleanup_abandoned).returns(TerminalSession.where(id: @session.id))

    assert_equal :reset_sent, @adapter.settle_abandoned!(@environment.id)
    assert_equal :released, @adapter.settle_abandoned!(@environment.id)
    assert_warm_after_reload

    @environment.update!(current_session: @session, last_heartbeat_at: 10.minutes.ago)
    assert_equal :failed, @adapter.settle_abandoned!(@environment.id)
    assert_equal "tearing_down", @environment.reload.state
  end

  test "a policy change committed while the cleaning runs retires the environment instead of freeing it" do
    @adapter.expects(:clean!).with do
      @runner.reuse_policy = "reset"
      assert Runners::Core::Management.save(@runner)
      true
    end.returns(:cleaned)

    release

    assert_equal "tearing_down", @environment.state
  end

  test "an unchanged policy at the end of the cleaning frees the environment" do
    @adapter.expects(:clean!).returns(:cleaned)

    release

    assert_warm
  end

  test "an abandoned session's environment is retired when the runner stopped being warm during the settlement" do
    @session.update_columns(state: "finished")
    TerminalSession.stubs(:cleanup_abandoned).returns(TerminalSession.where(id: @session.id))
    assert_equal :reset_sent, @adapter.settle_abandoned!(@environment.id)

    Runner.stubs(:reuse_policy_of).returns("reset", "fresh")
    assert_equal :released, @adapter.settle_abandoned!(@environment.id)

    assert_equal "tearing_down", @environment.reload.state
  end

  test "a changed policy moves the idle environments that no session holds to teardown, and leaves the busy one" do
    idle = create(:runner_environment, :allocated, runner: @runner, state: "idle", last_heartbeat_at: Time.current)
    other_runner_idle = create(:runner_environment, :allocated, state: "idle", last_heartbeat_at: Time.current)

    @runner.update!(reuse_policy: :reset)
    assert_equal "idle", idle.reload.state, "a save without Management does not retire"

    @runner.reuse_policy = "fresh"
    assert Runners::Core::Management.save(@runner)

    assert_equal "tearing_down", idle.reload.state
    assert_equal "idle", @environment.reload.state
    assert_equal @session.id, @environment.current_session_id
    assert_equal "idle", other_runner_idle.reload.state
  end

  test "a policy change that is refused retires nothing" do
    idle = create(:runner_environment, :allocated, runner: @runner, state: "idle", last_heartbeat_at: Time.current)

    @runner.reuse_policy = "reset"
    @runner.max_concurrency = 0
    assert_not Runners::Core::Management.save(@runner)

    assert_equal "idle", idle.reload.state
  end

  private

  def release(failed: false)
    @adapter.release!(@environment, @session, release_context(failed: failed))
    @environment.reload
  end

  def assert_warm
    assert_equal "idle", @environment.state
    assert_nil @environment.current_session_id
    assert_equal "pool-1", @environment.external_id
  end

  def assert_warm_after_reload
    @environment.reload
    assert_equal "idle", @environment.state
    assert_nil @environment.current_session_id
  end
end
