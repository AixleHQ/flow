# frozen_string_literal: true

require "test_helper"

# Runners::Machines (task 8a, decision 2): a session takes a free registered
# machine of its runner, one session per machine, until Runners::Allocator.
class Runners::MachinesTest < ActiveSupport::TestCase
  setup do
    @runner = create(:runner, :manual, name: "Build farm")
    @machine = create(:runner_environment, runner: @runner)
  end

  test "a session takes a free machine, and both sides record it, without touching the caller's session" do
    session = runner_session
    session.initial_prompt = "changed by the caller"

    assert_equal @machine, Runners::Core::Allocation.acquire!(session)
    assert_nil session.runner_environment_id, "the caller's object is not changed"
    assert_equal [ "initial_prompt" ], session.changed, "nor saved"
    assert_equal @machine.id, session.reload.runner_environment_id
    assert_equal session.id, @machine.reload.current_session_id
    assert_equal @machine, Runners::Core::Allocation.acquire!(session), "the session keeps the machine it holds"
  end

  test "no machine registered fails with a message that names the runner" do
    @machine.update!(state: :gone)

    error = assert_raises(Runners::Errors::NoEnvironment) { Runners::Core::Allocation.acquire!(runner_session) }

    assert_equal "runner_unreachable", error.reason
    assert_equal "Runner \"Build farm\" has no machine registered. Register a machine on it, or pick another runner.",
                 error.message
  end

  test "a revoked or deleted runner takes no session, with the message a launch gives" do
    session = runner_session
    Runners::Core::Registration.revoke_runner!(@runner)

    error = assert_raises(Runners::Errors::NoEnvironment) { Runners::Core::Allocation.acquire!(session) }

    assert_equal "Runner \"Build farm\" is revoked. Pick another runner for the session.", error.message
    assert_nil @machine.reload.current_session_id
  end

  test "every machine busy is a capacity wait" do
    Runners::Core::Allocation.acquire!(runner_session)

    error = assert_raises(ContainerRuntime::CapacityError) { Runners::Core::Allocation.acquire!(runner_session) }

    assert_equal "Waiting for a free machine on runner \"Build farm\" (1 of 1 busy).", error.message
  end

  test "a machine is free again after its reset" do
    first = runner_session
    Runners::Core::Allocation.acquire!(first)
    Runners::Infrastructure::Store::Environments.free!(@machine, first)

    assert_nil @machine.reload.current_session_id
    assert_equal @machine, Runners::Core::Allocation.acquire!(runner_session)
  end

  test "let_go! frees the machine the session holds" do
    session = runner_session
    @machine.update!(current_session_id: session.id)

    Runners::Infrastructure::Store::Environments.let_go!(session)

    assert_nil @machine.reload.current_session_id
  end

  test "let_go! leaves a machine that another session holds alone" do
    held = runner_session
    other = runner_session
    @machine.update!(current_session_id: held.id)

    Runners::Infrastructure::Store::Environments.let_go!(other)

    assert_equal held.id, @machine.reload.current_session_id
  end

  test "a failed machine is held by no session and takes none, whatever happens to the session" do
    first = runner_session
    Runners::Core::Allocation.acquire!(first)
    Runners::Adapters::Manual.new.fail!(@machine, "env.reset failed after session #{first.id}: reset_failed: volume in use")

    @machine.reload
    assert_equal "failed", @machine.state
    assert_nil @machine.current_session_id
    Runners::Infrastructure::Store::Environments.free!(@machine, first)
    first.destroy!
    assert_equal "failed", @machine.reload.state, "neither a late release nor the session's deletion frees it"
    assert_raises(Runners::Errors::NoEnvironment) { Runners::Core::Allocation.acquire!(runner_session) }
  end

  test "a runner whose every machine failed fails the launch at once, naming the machines and pointing to Revoke" do
    @machine.update!(display_name: "build-01")
    Runners::Adapters::Manual.new.fail!(@machine, "env.reset failed after session 7: reset_failed: volume in use")

    error = assert_raises(Runners::Errors::NoEnvironment) { Runners::Core::Allocation.acquire!(runner_session) }

    assert_equal "runner_unreachable", error.reason
    assert_equal "Runner \"Build farm\" has no machine that can take a session: its machine is out of rotation: " \
                 "build-01 (env.reset failed after session 7: reset_failed: volume in use). " \
                 "A failed machine stays out until it is revoked: revoke it on the runner page and register the host again with Add machine, or pick another runner.", error.message
  end

  test "any number of failed sessions in a row leave the machine in rotation, whatever their outcome" do
    5.times do
      session = runner_session
      Runners::Core::Allocation.acquire!(session)
      Runners::Infrastructure::Store::Environments.free!(@machine, session)
    end

    @machine.reload
    assert_equal [ "registered", nil, nil ], [ @machine.state, @machine.current_session_id, @machine.state_reason ]
    assert_equal @machine, Runners::Core::Allocation.acquire!(runner_session)
  end

  # == The sweep of the machines a stale session holds ==

  test "the sweep sends a stale session's machine the reset as that session, and frees it once the op completed" do
    session = abandoned_session
    host = ContainerRuntime::FakeHostRunner.new(@machine)

    assert_equal({ checked: 1, reset_sent: 1, released: 0, failed: 0, errors: 0 }, Runners::Core::Allocation.sweep_abandoned!)

    reset = RunnerOperation.latest_reset(@machine, session)
    assert_equal [ "env.reset", session.id ], [ reset.op, reset.terminal_session_id ]
    assert_equal %w[env.reset], host.ops
    assert_equal session.id, @machine.reload.current_session_id, "the machine is freed on the next run, which reads the outcome"

    assert_equal({ checked: 1, reset_sent: 0, released: 1, failed: 0, errors: 0 }, Runners::Core::Allocation.sweep_abandoned!)

    assert_equal [ "registered", nil, nil ], [ @machine.reload.state, @machine.current_session_id, @machine.state_reason ]
    assert_equal({ checked: 0, reset_sent: 0, released: 0, failed: 0, errors: 0 }, Runners::Core::Allocation.sweep_abandoned!)
    assert_equal @machine, Runners::Core::Allocation.acquire!(runner_session)
  ensure
    host&.stop
  end

  test "the sweep creates no second op while the first is open, and never waits for it" do
    session = abandoned_session
    host = ContainerRuntime::FakeHostRunner.new(@machine)
    host.answer_with("env.reset", :none)

    Runners::Core::Allocation.sweep_abandoned!
    counts = Runners::Core::Allocation.sweep_abandoned!

    assert_equal({ checked: 1, reset_sent: 0, released: 0, failed: 0, errors: 0 }, counts)
    assert_equal 1, RunnerOperation.where(op: "env.reset").count
    assert RunnerOperation.latest_reset(@machine, session).deliverable?
    assert_equal session.id, @machine.reload.current_session_id
  ensure
    host&.stop
  end

  test "the sweep fails the machine with the error the runner answered" do
    @machine.update!(display_name: "build-01")
    session = abandoned_session
    host = ContainerRuntime::FakeHostRunner.new(@machine)
    host.answer_with("env.reset", "status" => "error", "error" => { "class" => "reset_failed", "message" => "volume in use" })

    Runners::Core::Allocation.sweep_abandoned!
    counts = Runners::Core::Allocation.sweep_abandoned!

    assert_equal 1, counts[:failed]
    @machine.reload
    assert_equal [ "failed", nil ], [ @machine.state, @machine.current_session_id ]
    assert_equal "build-01 failed to reset after stale session #{session.id}: reset_failed: volume in use", @machine.state_reason
  ensure
    host&.stop
  end

  test "the sweep fails a machine whose reset expired after it was delivered" do
    assert_expired_reset_fails_machine(delivered: true)
  end

  test "the sweep fails a machine whose reset expired undelivered while the machine was heard" do
    assert_expired_reset_fails_machine(delivered: false)
  end

  test "the sweep leaves alone a machine whose session's admission is not released, and a free machine" do
    contact_lost = abandoned_session
    pool = SessionAdmissionPool.create!(key: "project:#{contact_lost.project_id}", limit: 4, policy_revision: 1)
    SessionAdmission.create!(terminal_session: contact_lost, session_admission_pool: pool, admitted_at: Time.current)
    free = create(:runner_environment, runner: @runner)

    counts = Runners::Core::Allocation.sweep_abandoned!

    assert_equal({ checked: 0, reset_sent: 0, released: 0, failed: 0, errors: 0 }, counts)
    assert_equal 0, RunnerOperation.count
    assert_equal contact_lost.id, @machine.reload.current_session_id
    assert_nil free.reload.current_session_id
  end

  test "a machine revoked between the query and the settling is untouched" do
    session = abandoned_session
    id = RunnerEnvironment.held_by_abandoned_session.pick(:id)
    Runners::Infrastructure::Store::Environments.let_go!(session)

    assert_equal :untouched, Runners::Adapters::Manual.new.settle_abandoned!(id)
    assert_equal 0, RunnerOperation.count
  end

  test "a machine whose session's admission is released, as well as one with none, is found" do
    session = abandoned_session
    pool = SessionAdmissionPool.create!(key: "project:#{session.project_id}", limit: 4, policy_revision: 1)
    admission = SessionAdmission.create!(terminal_session: session, session_admission_pool: pool, admitted_at: Time.current)
    assert_empty RunnerEnvironment.held_by_abandoned_session

    admission.update!(released_at: Time.current)

    assert_equal [ @machine ], RunnerEnvironment.held_by_abandoned_session.to_a
  end

  test "an error on one machine is logged and does not stop the others" do
    second = create(:runner_environment, runner: @runner)
    abandoned_session
    other = create(:runner_session, environment: second, runner_environment: nil, state: "failed")
    Runners::Core::Allocation.acquire!(other)
    failing = @machine.id
    adapter = Class.new(Runners::Adapters::Manual) do
      define_method(:settle_abandoned!) { |id| id == failing ? raise("boom") : :released }
    end.new
    Runners::Adapter.stubs(:for).returns(adapter)

    counts = Runners::Core::Allocation.sweep_abandoned!

    assert_equal({ checked: 2, reset_sent: 0, released: 1, failed: 0, errors: 1 }, counts)
  end

  test "a capacity wait counts only the machines that can come back" do
    failed = create(:runner_environment, runner: @runner)
    Runners::Adapters::Manual.new.fail!(failed, "env.reset failed after session 7: the runner did not answer")
    Runners::Core::Allocation.acquire!(runner_session)

    error = assert_raises(ContainerRuntime::CapacityError) { Runners::Core::Allocation.acquire!(runner_session) }

    assert_equal "Waiting for a free machine on runner \"Build farm\" (1 of 1 busy).", error.message
  end

  test "a late failure of a session that released the machine leaves the next session's hold alone" do
    first = runner_session
    observed = Runners::Core::Allocation.acquire!(first)
    Runners::Infrastructure::Store::Environments.free!(observed, first)
    second = runner_session
    Runners::Core::Allocation.acquire!(second)

    Runners::Adapters::Manual.new.fail!(observed, "env.reset failed after session #{first.id}: the runner did not answer", holder: first)

    @machine.reload
    assert_equal [ "registered", second.id, nil ], [ @machine.state, @machine.current_session_id, @machine.state_reason ]
    Runners::Adapters::Manual.new.fail!(observed, "refresh token reused")
    assert_equal [ "failed", nil ], [ @machine.reload.state, @machine.current_session_id ],
                 "without a holder, the machine fails whoever holds it"
  end

  test "availability is a result: available, none registered, or every machine failed" do
    assert_equal :available, Runners::Adapters::Manual::Availability.of(@runner).status
    Runners::Core::Allocation.acquire!(runner_session)
    assert Runners::Adapters::Manual::Availability.of(@runner).available?, "a busy machine can come back"

    Runners::Adapters::Manual.new.fail!(@machine, "env.reset failed after session 7: reset_failed: volume in use")
    failed = Runners::Adapters::Manual::Availability.of(@runner)
    assert_equal [ :all_failed, [ @machine ] ], [ failed.status, failed.failed ]

    @machine.update!(state: :gone)
    assert_equal :none_registered, Runners::Adapters::Manual::Availability.of(@runner).status
  end

  test "an offline machine is skipped while another is free" do
    @machine.update!(last_heartbeat_at: 2.minutes.ago)
    online = create(:runner_environment, runner: @runner)

    assert_equal online, Runners::Core::Allocation.acquire!(runner_session)
  end

  test "every machine offline refuses the launch with a message that names the runner" do
    @machine.update!(last_heartbeat_at: 2.minutes.ago)

    error = assert_raises(Runners::Errors::NoEnvironment) { Runners::Core::Allocation.acquire!(runner_session) }

    assert_equal "runner_unreachable", error.reason
    assert_match(/\ARunner "Build farm" has no machine online: its machine is offline \(#{@machine.display_name}\)/, error.message)
    assert_nil @machine.reload.current_session_id
  end

  test "an offline machine does not count as busy: the only reachable one busy is a capacity wait" do
    create(:runner_environment, runner: @runner, last_heartbeat_at: 2.minutes.ago)
    Runners::Core::Allocation.acquire!(runner_session)

    error = assert_raises(ContainerRuntime::CapacityError) { Runners::Core::Allocation.acquire!(runner_session) }

    assert_equal "Waiting for a free machine on runner \"Build farm\" (1 of 1 busy).", error.message
  end

  test "a busy machine that keeps sending heartbeats while it runs an op stays online, and a silent one is offline whatever op it holds" do
    holder = runner_session
    Runners::Core::Allocation.acquire!(holder)
    operation = Runners::Infrastructure::Operations::Queue.enqueue!(@machine.reload, op: "exec", payload: { "cmd" => "true" }, session: holder,
                                                              deadline_at: 5.minutes.from_now)
    operation.update!(state: :delivered, delivered_at: Time.current)

    @machine.update!(last_heartbeat_at: 30.seconds.ago)
    assert Runners::Adapters::Manual::Availability.of(@runner).available?

    @machine.update!(last_heartbeat_at: 5.minutes.ago)
    assert_equal :all_offline, Runners::Adapters::Manual::Availability.of(@runner).status, "a delivered op within its deadline no longer counts as heard"
  end

  test "the wait for a free machine carries the runner_capacity reason, not the cluster's" do
    Runners::Core::Allocation.acquire!(runner_session)

    error = assert_raises(ContainerRuntime::CapacityError) { Runners::Core::Allocation.acquire!(runner_session) }

    assert_equal "runner_capacity", error.reason
  end

  test "availability reports every machine offline, and failed machines only when none is registered" do
    @machine.update!(last_heartbeat_at: 2.minutes.ago)
    offline = Runners::Adapters::Manual::Availability.of(@runner)
    assert_equal [ :all_offline, [ @machine ] ], [ offline.status, offline.offline ]

    Runners::Adapters::Manual.new.fail!(@machine, "env.reset failed")
    assert_equal :all_failed, Runners::Adapters::Manual::Availability.of(@runner).status
  end

  test "a gone machine stays gone when it fails" do
    @machine.update!(state: :gone)

    Runners::Adapters::Manual.new.fail!(@machine, "held by stale session 1")

    assert_equal "gone", @machine.reload.state
  end

  test "a machine of another runner is never taken" do
    create(:runner_environment)

    Runners::Core::Allocation.acquire!(runner_session)

    assert_raises(ContainerRuntime::CapacityError) { Runners::Core::Allocation.acquire!(runner_session) }
  end

  test "a session that waits for a machine keeps waiting while the machine is offline, and starts when it is back" do
    session = waiting_runner_session
    @machine.update!(last_heartbeat_at: 20.seconds.ago)
    blocker = runner_session
    Runners::Core::Allocation.acquire!(blocker)
    @machine.update!(last_heartbeat_at: 2.minutes.ago)

    error = assert_raises(ContainerRuntime::CapacityError) { Runners::Core::Allocation.acquire!(session) }

    assert_equal "runner_capacity", error.reason
    assert_includes error.message, @machine.display_name
    assert_match(/offline/, error.message)

    @machine.update!(last_heartbeat_at: Time.current)
    Runners::Infrastructure::Store::Environments.free!(@machine, blocker)
    assert_equal @machine, Runners::Core::Allocation.acquire!(session)
  end

  test "a waiting session fails with the no-machine message once no machine was heard for 15 minutes" do
    session = waiting_runner_session
    @machine.update!(last_heartbeat_at: 16.minutes.ago)

    error = assert_raises(Runners::Errors::NoEnvironment) { Runners::Core::Allocation.acquire!(session) }

    assert_match(/\ARunner "Build farm" has no machine online: its machine is offline/, error.message)
  end

  test "a session that was not waiting fails at once when every machine is offline, however recently it was heard" do
    @machine.update!(last_heartbeat_at: 2.minutes.ago)
    session = runner_session
    pool = SessionAdmissionPool.create!(key: "project:#{session.project_id}", limit: 4, policy_revision: 1)
    SessionAdmission.create!(terminal_session: session, session_admission_pool: pool, wait_reason: "concurrency_limit")

    assert_raises(Runners::Errors::NoEnvironment) { Runners::Core::Allocation.acquire!(session.reload) }
  end

  test "a waiting session is still refused when every machine of the runner is failed" do
    session = waiting_runner_session
    @machine.update!(state: :failed, state_reason: "reset failed")

    error = assert_raises(Runners::Errors::NoEnvironment) { Runners::Core::Allocation.acquire!(session) }

    assert_match(/out of rotation/, error.message)
  end

  private

  def waiting_runner_session
    session = runner_session
    pool = SessionAdmissionPool.create!(key: "project:#{session.project_id}", limit: 4, policy_revision: 1)
    SessionAdmission.create!(terminal_session: session, session_admission_pool: pool,
                             wait_reason: Runners::Reasons::CAPACITY)
    session.reload
  end

  def runner_session
    create(:runner_session, environment: @machine, runner_environment: nil)
  end

  # A session that has ended and holds the machine, with no admission: its
  # cleanup will never run.
  def abandoned_session
    session = create(:runner_session, environment: @machine, runner_environment: nil, state: "failed")
    Runners::Core::Allocation.acquire!(session)
    session
  end

  def assert_expired_reset_fails_machine(delivered:)
    session = abandoned_session
    host = ContainerRuntime::FakeHostRunner.new(@machine)
    host.answer_with("env.reset", :none)
    Runners::Core::Allocation.sweep_abandoned!
    expire_reset(session, delivered: delivered)

    counts = Runners::Core::Allocation.sweep_abandoned!

    assert_equal 1, counts[:failed]
    assert_equal "failed", @machine.reload.state
    assert_match(/failed to reset after stale session #{session.id}: the runner did not answer/, @machine.state_reason)
    assert_equal 1, RunnerOperation.where(op: "env.reset").count, "no new reset is sent"
  ensure
    host&.stop
  end

  # The session's reset op past its deadline and expired, as the ops sweep leaves it.
  def expire_reset(session, delivered:)
    reset = RunnerOperation.latest_reset(@machine, session)
    reset.update_columns(deadline_at: 1.minute.ago, delivered_at: (2.minutes.ago if delivered))
    Runners::Infrastructure::Operations::Queue.record_result!(reset, status: "expired")
    @machine.update_columns(last_heartbeat_at: Time.current)
  end
end
