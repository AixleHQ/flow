# frozen_string_literal: true

require "test_helper"

class Runners::Infrastructure::CredentialsTest < ActiveSupport::TestCase
  setup do
    @runner = create(:runner, :manual)
    @environment = create(:runner_environment, runner: @runner)
  end

  test "a registration token is stored as its digest only and expires in an hour" do
    freeze_time
    token = Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner)

    credential = RunnerCredential.sole
    assert_equal "registration", credential.kind
    assert_equal RunnerCredential.digest(token), credential.token_digest
    assert_equal 1.hour.from_now, credential.expires_at
    assert_nil credential.runner_environment
    assert_not_includes credential.attributes.values.map(&:to_s), token
    assert_equal credential, Runners::Infrastructure::Credentials::Tokens.usable(token, kind: :registration)
  end

  test "registration tokens are minted for manual and coder runners only" do
    error = assert_raises(ArgumentError) { Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(create(:runner, :kubernetes)) }
    assert_match(/manual and coder/, error.message)
  end

  # == a token bound to an environment (runner-coder.md §8.1) ==

  test "a coder runner's token is bound to one environment of the runner in provisioning, and expires in an hour" do
    coder = create(:runner, :coder)
    environment = create(:runner_environment, :allocated, runner: coder)

    freeze_time do
      token = Runners::Infrastructure::Credentials::Tokens.mint_bound_registration!(environment)

      credential = RunnerCredential.find_by_token(token, kind: :registration)
      assert_equal environment, credential.runner_environment
      assert_equal Runners::Infrastructure::Credentials::Tokens::REGISTRATION_TTL.from_now, credential.expires_at
      assert_equal coder, credential.runner
    end
  end

  test "a coder runner's token needs an environment, and a manual runner's takes none" do
    assert_raises(ArgumentError) { Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(create(:runner, :coder)) }
    assert_raises(ArgumentError) do
      Runners::Infrastructure::Credentials::Tokens.mint_bound_registration!(create(:runner_environment, :allocated))
    end
    assert_empty RunnerCredential.where(kind: :registration)
  end

  test "one token is minted per environment, once, and only for an allocated environment of the runner in provisioning" do
    coder = create(:runner, :coder)
    environment = create(:runner_environment, :allocated, runner: coder)
    Runners::Infrastructure::Credentials::Tokens.mint_bound_registration!(environment)

    assert_raises(ArgumentError) { Runners::Infrastructure::Credentials::Tokens.mint_bound_registration!(environment) }

    other_runner = create(:runner_environment, :allocated)
    booting = create(:runner_environment, :allocated, runner: coder, state: "booting")
    manual_origin = create(:runner_environment, runner: coder, state: "provisioning")
    [ other_runner, booting, manual_origin ].each do |refused|
      assert_raises(ArgumentError, refused.state) { Runners::Infrastructure::Credentials::Tokens.mint_bound_registration!(refused) }
    end
    assert_equal 1, RunnerCredential.where(kind: :registration).count
  end

  test "a bound token is refused once its environment failed, is torn down or is gone, as every credential of one is" do
    coder = create(:runner, :coder)
    %w[failed tearing_down gone].each do |state|
      environment = create(:runner_environment, :allocated, runner: coder)
      token = Runners::Infrastructure::Credentials::Tokens.mint_bound_registration!(environment)
      assert Runners::Infrastructure::Credentials::Tokens.usable(token, kind: :registration), "usable while provisioning"

      environment.update!(state: state)

      assert_nil Runners::Infrastructure::Credentials::Tokens.usable(token, kind: :registration), state
    end
  end

  test "the credentials of an environment being torn down are refused" do
    environment = create(:runner_environment, :allocated, state: "idle")
    pair = Runners::Infrastructure::Credentials::Tokens.issue_pair!(environment)
    assert Runners::Infrastructure::Credentials::Tokens.usable(pair.access_token, kind: :access)

    environment.update!(state: "tearing_down")

    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(pair.access_token, kind: :access)
    assert_nil Runners::Infrastructure::Credentials::Tokens.refreshable(pair.refresh_token)
  end

  test "lock_runner! takes a retired runner's row, which lock_live_runner! refuses" do
    Runners::Core::Registration.revoke_runner!(@runner)

    assert_equal @runner, Runners::Infrastructure::Store::Locks.runner_shared!(@runner.id)
    error = assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Infrastructure::Store::Locks.live_runner_shared!(@runner.id) }
    assert_equal "runner_revoked", error.reason
  end

  test "a revoked or deleted runner mints no registration token" do
    deleted = create(:runner, :manual, company: @runner.company)
    Runners::Core::Registration.revoke_runner!(@runner)
    Runners::Core::Registration.delete_runner!(deleted)

    refusals = [ @runner, deleted ].map do |runner|
      assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(runner) }
    end

    assert_equal %w[runner_revoked runner_revoked], refusals.map(&:reason)
    assert_empty RunnerCredential.where(kind: :registration)
  end

  test "the credentials of a failed machine are refused, as a gone machine's are" do
    failed_environment = create(:runner_environment, runner: @runner)
    pair = Runners::Infrastructure::Credentials::Tokens.issue_pair!(failed_environment)
    assert Runners::Infrastructure::Credentials::Tokens.usable(pair.access_token, kind: :access)
    Runners::Adapters::Manual.new.fail!(failed_environment, "env.reset failed after session 1: boom")

    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(pair.access_token, kind: :access)
    assert_nil Runners::Infrastructure::Credentials::Tokens.refreshable(pair.refresh_token)
    error = assert_raises(Runners::Infrastructure::Credentials::Refused) do
      Runners::Core::Registration.refresh!(RunnerCredential.find_by_token(pair.refresh_token, kind: :refresh))
    end
    assert_equal "invalid_token", error.reason
  end

  test "a refresh token is refreshable unless revoked, of a gone environment, or expired unspent" do
    spent = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment).refresh_token
    Runners::Core::Registration.refresh!(RunnerCredential.find_by_token(spent, kind: :refresh))
    expiring = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment).refresh_token
    travel 30.days + 1.second
    live = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment)
    revoked = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment).refresh_token
    RunnerCredential.find_by_token(revoked, kind: :refresh).update!(revoked_at: Time.current)
    gone_environment = create(:runner_environment, runner: @runner)
    gone = Runners::Infrastructure::Credentials::Tokens.issue_pair!(gone_environment).refresh_token
    gone_environment.update!(state: :gone)

    assert Runners::Infrastructure::Credentials::Tokens.refreshable(live.refresh_token)
    assert Runners::Infrastructure::Credentials::Tokens.refreshable(spent), "a spent token passes so that rotate! detects its reuse"
    assert_nil Runners::Infrastructure::Credentials::Tokens.refreshable(live.access_token)
    assert_nil Runners::Infrastructure::Credentials::Tokens.refreshable(expiring)
    assert_nil Runners::Infrastructure::Credentials::Tokens.refreshable(revoked)
    assert_nil Runners::Infrastructure::Credentials::Tokens.refreshable(gone)
    assert_nil Runners::Infrastructure::Credentials::Tokens.refreshable("arref_not-a-token")
  end

  test "a registration token is unusable once used, revoked or expired" do
    used = Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner)
    RunnerCredential.find_by_token(used, kind: :registration).update!(used_at: Time.current, runner_environment: @environment)
    revoked = Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner)
    RunnerCredential.find_by_token(revoked, kind: :registration).update!(revoked_at: Time.current)
    expiring = Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner)

    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(used, kind: :registration)
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(revoked, kind: :registration)
    travel 1.hour + 1.second
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(expiring, kind: :registration)
  end

  test "a token is usable only as its own kind" do
    pair = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment)

    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(pair.refresh_token, kind: :access)
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(pair.access_token, kind: :registration)
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable("", kind: :access)
    assert Runners::Infrastructure::Credentials::Tokens.usable(pair.access_token, kind: :access)
  end

  test "a pair is an hour-long access token and a 30-day refresh token of one family" do
    freeze_time
    pair = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment)

    access = RunnerCredential.find_by_token(pair.access_token, kind: :access)
    refresh = RunnerCredential.find_by_token(pair.refresh_token, kind: :refresh)
    assert_equal 1.hour.from_now, access.expires_at
    assert_equal 30.days.from_now, refresh.expires_at
    assert_equal access.family_id, refresh.family_id
    assert_equal [ @environment ] * 2, [ access.runner_environment, refresh.runner_environment ]
    assert_equal [ access.expires_at, refresh.expires_at ], [ pair.access_token_expires_at, pair.refresh_token_expires_at ]
  end

  test "a refresh rotates into a new pair of the same family and is spent" do
    first = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment)
    refresh = RunnerCredential.find_by_token(first.refresh_token, kind: :refresh)

    second = Runners::Core::Registration.refresh!(refresh)

    assert refresh.reload.used?
    assert_not_equal first.refresh_token, second.refresh_token
    assert_equal refresh.family_id, RunnerCredential.find_by_token(second.refresh_token, kind: :refresh).family_id
    assert Runners::Infrastructure::Credentials::Tokens.usable(second.access_token, kind: :access)
  end

  test "reusing a spent refresh token revokes the whole family and moves the machine to failed, with the reason" do
    first = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment)
    old_refresh = RunnerCredential.find_by_token(first.refresh_token, kind: :refresh)
    second = Runners::Core::Registration.refresh!(old_refresh)
    Runners::Infrastructure::Credentials::Tokens.record_use!(RunnerCredential.find_by_token(second.access_token, kind: :access))
    other_machine = Runners::Infrastructure::Credentials::Tokens.issue_pair!(create(:runner_environment, runner: @runner))

    error = assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(old_refresh.reload) }

    assert_equal "credential_reuse_detected", error.reason
    assert_equal "failed", @environment.reload.state
    assert_equal "credential reuse detected", @environment.state_reason
    assert RunnerCredential.where(family_id: old_refresh.family_id).all?(&:revoked?)
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(second.access_token, kind: :access)
    assert Runners::Infrastructure::Credentials::Tokens.usable(other_machine.access_token, kind: :access)
  end

  # == a retry after a lost response (§9.2) ==

  test "a spent refresh token presented again within the window, its pair unused, rotates as a retry" do
    first = refresh_credential(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment))
    lost = Runners::Core::Registration.refresh!(first)
    spent_at = first.reload.used_at
    travel 30.seconds

    retried = Runners::Core::Registration.refresh!(first.reload)

    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(lost.access_token, kind: :access)
    assert_nil Runners::Infrastructure::Credentials::Tokens.refreshable(lost.refresh_token)
    assert Runners::Infrastructure::Credentials::Tokens.usable(retried.access_token, kind: :access)
    fresh = refresh_credential(retried)
    assert_equal [ first.family_id, first.id ], [ fresh.family_id, fresh.rotated_from_id ]
    assert_equal spent_at, first.reload.used_at, "a retry does not extend the window"
    assert_nil @environment.reload.state_reason
    assert Runners::Core::Registration.refresh!(fresh), "the retried pair rotates in turn"
  end

  test "a second retry within the window revokes the first retry's pair, and the window counts from the spend" do
    first = refresh_credential(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment))
    Runners::Core::Registration.refresh!(first)
    travel 20.seconds
    once = Runners::Core::Registration.refresh!(first.reload)
    travel 20.seconds

    twice = Runners::Core::Registration.refresh!(first.reload)

    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(once.access_token, kind: :access)
    assert_nil Runners::Infrastructure::Credentials::Tokens.refreshable(once.refresh_token)
    assert Runners::Infrastructure::Credentials::Tokens.usable(twice.access_token, kind: :access)
    travel 21.seconds
    assert_reuse_detected first
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(twice.access_token, kind: :access)
  end

  test "a spent refresh token is reuse once the pair it issued was used, by its access or its refresh token" do
    used_access = refresh_credential(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment))
    by_access = Runners::Core::Registration.refresh!(used_access)
    Runners::Infrastructure::Credentials::Tokens.record_use!(RunnerCredential.find_by_token(by_access.access_token, kind: :access))
    assert_reuse_detected used_access

    other = create(:runner_environment, runner: @runner)
    used_refresh = refresh_credential(Runners::Infrastructure::Credentials::Tokens.issue_pair!(other))
    Runners::Core::Registration.refresh!(refresh_credential(Runners::Core::Registration.refresh!(used_refresh)))
    assert_reuse_detected used_refresh.reload
  end

  test "a spent refresh token presented 61 seconds after the spend is reuse, its pair unused" do
    first = refresh_credential(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment))
    lost = Runners::Core::Registration.refresh!(first)
    travel Runners::Infrastructure::Credentials::Rotation::RETRY_WINDOW + 1.second

    assert_reuse_detected first.reload
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(lost.access_token, kind: :access)
  end

  test "a refresh token two rotations old is reuse within the window" do
    first = refresh_credential(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment))
    second = refresh_credential(Runners::Core::Registration.refresh!(first))
    newest = Runners::Core::Registration.refresh!(second)

    assert_reuse_detected first.reload
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(newest.access_token, kind: :access)
  end

  test "a spent refresh token of a revoked runner or a gone environment is refused within the window, as before" do
    revoked = refresh_credential(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment))
    Runners::Core::Registration.refresh!(revoked)
    Runners::Core::Registration.revoke_runner!(@runner)
    gone_environment = create(:runner_environment, runner: create(:runner, :manual, company: @runner.company))
    gone = refresh_credential(Runners::Infrastructure::Credentials::Tokens.issue_pair!(gone_environment))
    Runners::Core::Registration.refresh!(gone)
    gone_environment.update!(state: :gone)

    assert_equal "runner_revoked", assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(revoked.reload) }.reason
    assert_equal "invalid_token", assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(gone.reload) }.reason
    assert_equal 4, RunnerCredential.where(runner_environment: gone_environment).count, "no pair is issued"
    assert_nil gone_environment.reload.state_reason
  end

  test "recording an access token's use writes it once" do
    access = RunnerCredential.find_by_token(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment).access_token, kind: :access)
    freeze_time

    Runners::Infrastructure::Credentials::Tokens.record_use!(access)
    travel 1.minute
    Runners::Infrastructure::Credentials::Tokens.record_use!(RunnerCredential.find(access.id))

    assert_equal 1.minute.ago, access.reload.used_at
  end

  test "an access token revoked after it was read records no use and is refused" do
    access = RunnerCredential.find_by_token(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment).access_token, kind: :access)
    RunnerCredential.where(id: access.id).update_all(revoked_at: Time.current)

    assert_not Runners::Infrastructure::Credentials::Tokens.record_use!(access)
    assert_nil access.reload.used_at
  end

  test "an access token another request marked used first is still accepted" do
    access = RunnerCredential.find_by_token(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment).access_token, kind: :access)
    Runners::Infrastructure::Credentials::Tokens.record_use!(RunnerCredential.find(access.id))

    assert Runners::Infrastructure::Credentials::Tokens.record_use!(access)
  end

  test "a spent refresh token replayed after its own expiry still revokes the live family" do
    first = RunnerCredential.find_by_token(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment).refresh_token, kind: :refresh)
    second = RunnerCredential.find_by_token(Runners::Core::Registration.refresh!(first).refresh_token, kind: :refresh)
    travel 29.days
    newest = Runners::Core::Registration.refresh!(second)
    travel 2.days

    error = assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(first.reload) }

    assert_equal "credential_reuse_detected", error.reason
    assert_equal "credential reuse detected", @environment.reload.state_reason
    assert RunnerCredential.find_by_token(newest.refresh_token, kind: :refresh).revoked?
    assert_empty RunnerCredential.where(family_id: first.family_id).unrevoked
  end

  test "a refresh token unused for 30 days, or revoked, rotates into nothing" do
    expiring = RunnerCredential.find_by_token(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment).refresh_token, kind: :refresh)
    revoked = RunnerCredential.find_by_token(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment).refresh_token, kind: :refresh)
    revoked.update!(revoked_at: Time.current)

    assert_equal "invalid_token", assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(revoked) }.reason
    travel 30.days + 1.second
    assert_equal "invalid_token", assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(expiring) }.reason
    assert_not expiring.reload.used?
  end

  test "credentials of a gone environment are refused even when their rows are not revoked" do
    pair = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment)
    refresh = RunnerCredential.find_by_token(pair.refresh_token, kind: :refresh)
    @environment.update!(state: :gone)

    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(pair.access_token, kind: :access)
    assert_equal "invalid_token", assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(refresh) }.reason
    assert_not refresh.reload.used?
    assert_equal 2, RunnerCredential.where(runner_environment: @environment).unrevoked.count
  end

  test "revoking or deleting a runner revokes every credential it has, and only its own" do
    pair = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment)
    registration = Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner)
    deleted = create(:runner, :manual, company: @runner.company)
    deleted_registration = Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(deleted)
    other = Runners::Infrastructure::Credentials::Tokens.issue_pair!(create(:runner_environment, runner: create(:runner, :manual)))

    Runners::Core::Registration.revoke_runner!(@runner)
    Runners::Core::Registration.delete_runner!(deleted)

    assert_empty @runner.credentials.unrevoked
    assert_empty deleted.credentials.unrevoked
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(pair.access_token, kind: :access)
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(registration, kind: :registration)
    assert_nil Runners::Infrastructure::Credentials::Tokens.usable(deleted_registration, kind: :registration)
    assert Runners::Infrastructure::Credentials::Tokens.usable(other.access_token, kind: :access)
  end

  test "a revoked runner issues no pair, by rotation or by registration" do
    refresh = RunnerCredential.find_by_token(Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment).refresh_token, kind: :refresh)
    registration = RunnerCredential.find_by_token(Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner), kind: :registration)
    Runners::Core::Registration.revoke_runner!(@runner)

    rotation = assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(refresh) }
    registering = assert_raises(Runners::Infrastructure::Credentials::Refused) do
      Runners::Core::Registration.register!(registration, name: "build-01", os: "linux", arch: "amd64", facts: {},
                                                    auto_update: true,
                                                    runner_version: "1.4.0", protocol_version: "1")
    end

    assert_equal %w[runner_revoked runner_revoked], [ rotation.reason, registering.reason ]
    assert_equal 1, RunnerEnvironment.count
  end

  test "a machine whose refresh token was reused is not given a session" do
    pair = Runners::Infrastructure::Credentials::Tokens.issue_pair!(@environment)
    refresh = RunnerCredential.find_by_token(pair.refresh_token, kind: :refresh)
    Runners::Infrastructure::Credentials::Tokens.record_use!(
      RunnerCredential.find_by_token(Runners::Core::Registration.refresh!(refresh).access_token, kind: :access)
    )
    holder = create(:runner_session, environment: @environment, runner_environment: nil)
    @environment.update!(current_session: holder)

    assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(refresh.reload) }

    assert_nil @environment.reload.current_session_id, "a failed machine is held by no session"
    session = create(:runner_session, environment: @environment, runner_environment: nil)
    error = assert_raises(Runners::Errors::NoEnvironment) { Runners::Core::Allocation.acquire!(session) }
    assert_match(/its machine is out of rotation: .*\(credential reuse detected\)/, error.message)
    assert_nil session.reload.runner_environment_id
  end

  # == reuse of a refresh token: the machine fails through the allocator, for both types ==

  test "a refresh token reused on an allocated environment revokes the family, fails a live session and tears the environment down" do
    adapter = with_fake_provisioned_adapter
    environment = create(:runner_environment, :allocated, state: "idle", last_heartbeat_at: Time.current)
    pair = Runners::Infrastructure::Credentials::Tokens.issue_pair!(environment)
    refresh = refresh_credential(pair)
    Runners::Infrastructure::Credentials::Tokens.record_use!(RunnerCredential.find_by_token(Runners::Core::Registration.refresh!(refresh).access_token, kind: :access))
    session = create(:runner_session, environment: environment, runner_environment: nil)
    Runners::Core::Allocation.acquire!(session)

    assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(refresh.reload) }

    assert_empty RunnerCredential.where(runner_environment: environment).unrevoked
    assert_equal "gone", environment.reload.state, "failed, then torn down by its adapter"
    assert_equal "credential reuse detected", environment.state_reason
    assert_nil environment.current_session_id
    assert_includes adapter.calls, [ :fail, environment.id, "credential reuse detected" ]
  end

  private

  def refresh_credential(pair)
    RunnerCredential.find_by_token(pair.refresh_token, kind: :refresh)
  end

  def assert_reuse_detected(credential)
    error = assert_raises(Runners::Infrastructure::Credentials::Refused) { Runners::Core::Registration.refresh!(credential) }
    assert_equal "credential_reuse_detected", error.reason
    assert_equal "credential reuse detected", credential.runner_environment.reload.state_reason
    assert_empty RunnerCredential.where(family_id: credential.family_id).unrevoked
  end
end
