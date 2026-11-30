# frozen_string_literal: true

require "test_helper"

# A runner's revocation and the issuance of a pair race on separate database
# connections (docs/design/agent-runtimes/DESIGN.md §9.3). Whichever takes the
# runner's row first, no unrevoked credential of the runner survives: an
# issuance that holds the row has its pair revoked once the revocation gets the
# row, and one that waits for it is refused. Each race is forced into its order
# by holding one side's transaction open until the other is seen waiting on a
# lock. An unregister races a revocation the same way, since both revoke the
# same credential rows, and so does the minting of a registration token. The racing work commits on its own connections, so this
# test opts out of the transactional wrapper and cleans up after itself.
class Runners::Core::RevocationConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  LOCK_WAIT_TIMEOUT = 10 # seconds

  setup do
    # Each race is ordered by holding one side's transaction open around a core
    # method, which refuses to run inside one because of its IO after the commit
    # (runner-layers.md §7.1 rule 3). The guard is lifted here: the order of the locks
    # is what these tests prove, and the method's work commits with the test's
    # transaction.
    Runners::Infrastructure::Store::Transactions.stubs(:none_open!)
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @runner = create(:runner, :manual, company: @company, created_by: @user)
  end

  teardown do
    # Its environments and credentials go with it, by ON DELETE CASCADE.
    Runner.where(id: @runner.id).delete_all
    @user.company_memberships.delete_all
    UserIdentity.where(user_id: @user.id).delete_all
    UserSession.where(user_id: @user.id).delete_all
    @user.delete
    CompanyAuthPolicy.where(company_id: @company.id).delete_all
    IdentityProvider.where(company_id: @company.id).delete_all
    @company.delete
  end

  test "a revocation that waits on a refresh rotation revokes the pair it issued" do
    environment = create(:runner_environment, runner: @runner)
    refresh = refresh_credential(Runners::Infrastructure::Credentials::Tokens.issue_pair!(environment))

    issued = issue_then_revoke { Runners::Core::Registration.refresh!(RunnerCredential.find(refresh.id)) }

    assert RunnerCredential.find_by_token(issued.access_token, kind: :access).revoked?
    assert_empty RunnerCredential.where(runner_id: @runner.id).unrevoked
  end

  test "a revocation that waits on a registration revokes the pair it issued" do
    registration = RunnerCredential.find_by_token(Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner), kind: :registration)

    issued = issue_then_revoke { register(RunnerCredential.find(registration.id)).pair }

    assert RunnerCredential.find_by_token(issued.refresh_token, kind: :refresh).revoked?
    assert_empty RunnerCredential.where(runner_id: @runner.id).unrevoked
  end

  test "a rotation and a registration that wait on a revocation are refused" do
    environment = create(:runner_environment, runner: @runner)
    refresh = refresh_credential(Runners::Infrastructure::Credentials::Tokens.issue_pair!(environment))
    registration = RunnerCredential.find_by_token(Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner), kind: :registration)

    refusals = revoke_then_issue(
      -> { Runners::Core::Registration.refresh!(RunnerCredential.find(refresh.id)) },
      -> { register(RunnerCredential.find(registration.id)) }
    )

    assert refusals.all?(Runners::Infrastructure::Credentials::Refused), refusals.inspect
    assert_equal 1, RunnerEnvironment.where(runner_id: @runner.id).count
    assert_empty RunnerCredential.where(runner_id: @runner.id).unrevoked
  end

  test "a revocation that waits on a registration-token mint revokes the token it minted" do
    token = issue_then_revoke { Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(Runner.find(@runner.id)) }

    assert RunnerCredential.find_by_token(token, kind: :registration).revoked?
    assert_empty RunnerCredential.where(runner_id: @runner.id).unrevoked
  end

  test "a registration-token mint that waits on a revocation is refused" do
    refusals = revoke_then_issue(-> { Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(Runner.find(@runner.id)) })

    assert_equal [ "runner_revoked" ], refusals.map(&:reason)
    assert_empty RunnerCredential.where(runner_id: @runner.id)
  end

  test "a revocation that waits on an unregister finds the machine gone and its credentials revoked" do
    environment = create(:runner_environment, runner: @runner)
    Runners::Infrastructure::Credentials::Tokens.issue_pair!(environment)

    issue_then_revoke { Runners::Core::Registration.end_registration!(RunnerEnvironment.find(environment.id)) }

    assert environment.reload.gone?
    assert @runner.reload.revoked?
    assert_empty RunnerCredential.where(runner_id: @runner.id).unrevoked
  end

  # The lock path of the end of a registration accepts a retired runner
  # (Credentials.lock_runner!), so a machine's own unregister that waited for the
  # revocation ends the machine instead of being refused (runner-coder.md §6.1).
  test "an unregister that waits on a revocation still ends the machine, and leaves no credential unrevoked" do
    environment = create(:runner_environment, runner: @runner)
    Runners::Infrastructure::Credentials::Tokens.issue_pair!(environment)

    results = revoke_then_issue(-> { Runners::Core::Registration.end_registration!(RunnerEnvironment.find(environment.id)) })

    assert_not results.any?(Runners::Infrastructure::Credentials::Refused), results.inspect
    assert environment.reload.gone?
    assert_empty RunnerCredential.where(runner_id: @runner.id).unrevoked
  end

  test "a revocation ends every machine of the runner, whichever lock it takes first" do
    machines = create_list(:runner_environment, 2, runner: @runner)
    machines.each { |machine| Runners::Infrastructure::Credentials::Tokens.issue_pair!(machine) }

    issue_then_revoke { Runners::Core::Registration.end_registration!(RunnerEnvironment.find(machines.first.id)) }

    assert_equal %w[gone gone], machines.map { |machine| machine.reload.state }
    assert_empty RunnerCredential.where(runner_id: @runner.id).unrevoked
  end

  private

  # The issuance commits only once the revocation is waiting on a lock.
  def issue_then_revoke(&issue)
    issued = Queue.new
    release = Queue.new
    issuer = Thread.new do
      on_own_connection do
        ActiveRecord::Base.transaction do
          pair = issue.call
          issued << true
          release.pop
          pair
        end
      end
    end
    issued.pop(timeout: LOCK_WAIT_TIMEOUT) || flunk("the issuance never finished")
    revoker_pid = Queue.new
    revoker = Thread.new do
      on_own_connection do
        revoker_pid << backend_pid
        Runners::Core::Registration.revoke_runner!(Runner.find(@runner.id))
      end
    end
    wait_until_waiting_on_lock(revoker_pid.pop(timeout: LOCK_WAIT_TIMEOUT))
    release << true
    revoker.value
    issuer.value
  ensure
    release << true
    [ issuer, revoker ].compact.each(&:join)
  end

  # The revocation commits only once every issuer is waiting on a lock.
  def revoke_then_issue(*issues)
    revoked = Queue.new
    release = Queue.new
    revoker = Thread.new do
      on_own_connection do
        ActiveRecord::Base.transaction do
          Runners::Core::Registration.revoke_runner!(Runner.find(@runner.id))
          revoked << true
          release.pop
        end
      end
    end
    revoked.pop(timeout: LOCK_WAIT_TIMEOUT) || flunk("the revocation never finished")
    pids = Queue.new
    issuers = issues.map do |issue|
      Thread.new do
        on_own_connection do
          pids << backend_pid
          issue.call
        rescue Runners::Infrastructure::Credentials::Refused => refusal
          refusal
        end
      end
    end
    issues.size.times { wait_until_waiting_on_lock(pids.pop(timeout: LOCK_WAIT_TIMEOUT)) }
    release << true
    revoker.value
    issuers.map(&:value)
  ensure
    release << true
    [ revoker, *issuers ].compact.each(&:join)
  end

  def on_own_connection(&)
    ActiveRecord::Base.connection_pool.with_connection(&)
  end

  def backend_pid
    ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
  end

  # Uncached: the test runs inside the executor, whose query cache would answer
  # every poll with the first one's result.
  def wait_until_waiting_on_lock(pid)
    deadline = Time.current + LOCK_WAIT_TIMEOUT
    query = "SELECT wait_event_type FROM pg_stat_activity WHERE pid = #{Integer(pid)}"
    until ActiveRecord::Base.uncached { ActiveRecord::Base.connection.select_value(query) } == "Lock"
      flunk "backend #{pid} never waited on a lock" if Time.current > deadline
      sleep 0.01
    end
  end

  def refresh_credential(pair)
    RunnerCredential.find_by_token(pair.refresh_token, kind: :refresh)
  end

  def register(credential)
    Runners::Core::Registration.register!(credential, name: "build-01", os: "linux", arch: "amd64", facts: {},
                                                auto_update: true, runner_version: "1.4.0", protocol_version: "1")
  end
end
