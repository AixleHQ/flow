# frozen_string_literal: true

require "test_helper"

# The release of a warm `coder` environment races a save of its runner's policy on separate
# database connections (docs/design/agent-runtimes/runner-coder.md §18.5). The release frees
# the environment under the runner's shared lock (`Locks.runner_shared!`), and the save
# updates the runner's row, which that lock holds off. Each race is forced into its order by
# holding one side open until the other is seen waiting on a lock, so both orderings are
# proved, not assumed:
#
# - the release holds the lock first: the save waits for it. The release frees the
#   environment, and the save then retires it only when the policy changed;
# - the save holds the row first: the release waits for it, reads the policy the save
#   committed, and retires the environment when it changed and frees it when it did not.
#
# The racing work commits on its own connections, so this test opts out of the transactional
# wrapper and cleans up after itself.
class Runners::Adapters::CoderWarmConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  LOCK_WAIT_TIMEOUT = 10 # seconds

  setup do
    # Each race is ordered by holding one side's transaction open around a core method, which
    # refuses to run inside one because of its IO after the commit (runner-layers.md §7.1
    # rule 3). The guard is lifted here: the order of the locks is what these tests prove.
    Runners::Infrastructure::Store::Transactions.stubs(:none_open!)
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    @integration = create(:integration, :coder, :active, company: @company, connected_by: @user)
    @runner = create(:runner, :coder, company: @company, created_by: @user, integration: @integration, reuse_policy: :reuse,
                                      max_environments: 3)
    @environment = create(:runner_environment, :allocated, runner: @runner, state: "idle", last_heartbeat_at: Time.current,
                                                           external_id: "pool-1")
    @session = create(:runner_session, environment: @environment, runner_environment: nil, project: @project, user: @user)
    @environment.update!(current_session: @session)
    @host_runner = ContainerRuntime::FakeHostRunner.new(@environment)
    @adapter = Runners::Adapters::Coder.new
  end

  teardown do
    @host_runner.stop
    RunnerEnvironment.where(runner_id: @runner.id).update_all(current_session_id: nil)
    TerminalSession.where(id: @session.id).delete_all
    Runner.where(id: @runner.id).delete_all
    @integration.delete
    @project.delete
    @user.company_memberships.delete_all
    UserIdentity.where(user_id: @user.id).delete_all
    UserSession.where(user_id: @user.id).delete_all
    @user.delete
    CompanyAuthPolicy.where(company_id: @company.id).delete_all
    IdentityProvider.where(company_id: @company.id).delete_all
    @company.delete
  end

  test "a release that holds the runner's lock first makes the policy save wait, and the changed policy then retires the environment" do
    release_first { |runner| runner.reuse_policy = "reset" }

    assert_equal "reset", @runner.reload.reuse_policy
    assert_environment "tearing_down"
  end

  test "a release that holds the runner's lock first makes a save that keeps the policy wait, and the environment stays warm" do
    release_first { |runner| runner.name = "#{runner.name} renamed" }

    assert_equal "reuse", @runner.reload.reuse_policy
    assert_environment "idle"
  end

  test "a policy save that holds the runner's row first makes the release wait, and the changed policy retires the environment" do
    save_first { |runner| runner.reuse_policy = "reset" }

    assert_equal "reset", @runner.reload.reuse_policy
    assert_environment "tearing_down"
  end

  test "a policy save that holds the runner's row first makes the release wait, and a kept policy frees the environment" do
    save_first { |runner| runner.name = "#{runner.name} renamed" }

    assert_equal "reuse", @runner.reload.reuse_policy
    assert_environment "idle"
  end

  private

  # The release takes the runner's shared lock and is paused holding it, until the save is
  # seen waiting on the runner's row.
  def release_first(&change)
    locked = Queue.new
    proceed = Queue.new
    original = Runners::Infrastructure::Store::Locks.method(:runner_shared!)
    releaser = nil
    Runners::Infrastructure::Store::Locks.stubs(:runner_shared!).with do |runner_id|
      original.call(runner_id)
      if Thread.current == releaser
        locked << true
        proceed.pop(timeout: LOCK_WAIT_TIMEOUT) || raise("the save was never seen waiting")
      end
      true
    end.returns(nil)
    releaser = Thread.new { release }
    locked.pop(timeout: LOCK_WAIT_TIMEOUT) || flunk("the release never took the runner's lock")
    pid = Queue.new
    saver = Thread.new { save(pid, &change) }
    wait_until_waiting_on_lock(pid.pop(timeout: LOCK_WAIT_TIMEOUT))
    proceed << true
    [ releaser, saver ].each(&:value)
  ensure
    proceed << true
    [ releaser, saver ].compact.each(&:join)
  end

  # The save takes the runner's row and keeps its transaction open, until the release,
  # which has finished its cleaning, is seen waiting on that row.
  def save_first(&change)
    saved = Queue.new
    proceed = Queue.new
    saver = Thread.new { save(Queue.new, saved: saved, proceed: proceed, &change) }
    saved.pop(timeout: LOCK_WAIT_TIMEOUT) || flunk("the save never took the runner's row")
    pid = Queue.new
    releaser = Thread.new { release(pid) }
    wait_until_waiting_on_lock(pid.pop(timeout: LOCK_WAIT_TIMEOUT))
    proceed << true
    [ saver, releaser ].each(&:value)
  ensure
    proceed << true
    [ saver, releaser ].compact.each(&:join)
  end

  def release(pid = Queue.new)
    ActiveRecord::Base.connection_pool.with_connection do
      pid << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
      @adapter.release!(RunnerEnvironment.find(@environment.id), TerminalSession.find(@session.id), release_context)
    end
  end

  # Saves the runner as the page does (Management.save). With `saved` and `proceed`, the
  # transaction stays open after the save until `proceed` is answered.
  def save(pid, saved: nil, proceed: nil)
    ActiveRecord::Base.connection_pool.with_connection do
      pid << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
      runner = Runner.find(@runner.id)
      yield runner
      Runner.transaction do
        assert Runners::Core::Management.save(runner)
        saved&.push(true)
        proceed&.pop(timeout: LOCK_WAIT_TIMEOUT) || raise("the release was never seen waiting") if proceed
      end
    end
  end

  def assert_environment(state)
    environment = @environment.reload
    assert_equal state, environment.state
    assert_nil environment.current_session_id
  end

  # Uncached: the test runs inside the executor, whose query cache would answer every look
  # with the first one's result.
  def wait_until_waiting_on_lock(pid)
    deadline = Time.current + LOCK_WAIT_TIMEOUT
    query = "SELECT wait_event_type FROM pg_stat_activity WHERE pid = #{Integer(pid)}"
    until ActiveRecord::Base.uncached { ActiveRecord::Base.connection.select_value(query) } == "Lock"
      flunk "backend #{pid} never waited on a lock" if Time.current > deadline
      sleep 0.01
    end
  end
end
