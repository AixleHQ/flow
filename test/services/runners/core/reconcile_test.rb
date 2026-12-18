# frozen_string_literal: true

require "test_helper"

# Runners::Core::Allocation.reconcile! (docs/design/agent-runtimes/runner-coder.md §11), one
# test per row, with a `coder` runner whose Coder is FakeCoder behind WebMock.
class Runners::Core::ReconcileTest < ActiveSupport::TestCase
  setup do
    resolve_hosts_publicly!
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @integration = create(:integration, :coder, :active, company: @company, connected_by: @user)
    @coder = FakeCoder.new(@integration)
    @locks = Coder::Infrastructure::LockService.new(@integration)
    @runner = create(:runner, :coder, company: @company, created_by: @user, integration: @integration, max_environments: 10)
    @previous_cap = Settings.runners.max_teardowns_per_run
    Settings.runners.max_teardowns_per_run = 3
  end

  teardown do
    Settings.runners.max_teardowns_per_run = @previous_cap
  end

  # An environment of the runner with a workspace it holds on the integration.
  def environment(state:, name: "pool-#{SecureRandom.hex(3)}", **attributes)
    @coder.add(name)
    row = create(:runner_environment, :allocated, runner: @runner, state: state, external_id: name, **attributes)
    @locks.acquire(workspace_name: name, workspace_id: "id-#{name}", holder: Coder::Holder.environment(row.id))
    row
  end

  def reconcile(now: Time.current) = Runners::Core::Allocation.reconcile!(now: now)

  def hold_of(row) = @locks.held_by(holder: Coder::Holder.environment(row.id))

  test "an idle environment that no session holds and nobody hears is retired, and its workspace is deleted" do
    row = environment(state: "idle", last_heartbeat_at: 3.minutes.ago)

    counts = reconcile

    assert_equal "tearing_down", row.reload.state
    assert_equal "#{row.key} was not heard for 90 seconds while idle", row.state_reason
    assert_equal [ row.external_id ], @coder.deleted
    assert_equal 1, counts[:retired]
  end

  test "an idle environment heard within 90 seconds, and a held one, are not retired" do
    heard = environment(state: "idle", last_heartbeat_at: 60.seconds.ago)
    held = environment(state: "idle", last_heartbeat_at: 10.minutes.ago)
    held.update!(current_session: create(:runner_session, environment: held, runner_environment: nil))

    counts = reconcile

    assert_equal "idle", heard.reload.state
    assert_equal "idle", held.reload.state
    assert_equal 0, counts[:retired]
    assert_empty @coder.deleted
  end

  test "the retirement of silent idle environments is capped by the teardowns of a run" do
    rows = Array.new(5) { environment(state: "idle", last_heartbeat_at: 1.hour.ago) }

    reconcile

    assert_equal 5, rows.count { |row| row.reload.tearing_down? }
    assert_equal 3, @coder.deleted.size
  end

  test "a failed environment begins its teardown, and its workspace is deleted" do
    row = environment(state: "failed", state_reason: "The install failed")

    counts = reconcile

    assert_equal "tearing_down", row.reload.state
    assert_equal "The install failed", row.state_reason
    assert_equal [ row.external_id ], @coder.deleted
    assert_equal 1, counts[:failed]
  end

  test "a tearing down environment is deleted again until Coder reports the workspace gone" do
    row = environment(state: "tearing_down")

    reconcile
    assert_equal "tearing_down", row.reload.state
    assert_equal [ row.external_id ], @coder.deleted

    @coder.finish_delete(row.external_id)
    reconcile

    assert_equal "gone", row.reload.state
    assert_nil hold_of(row), "the integration released the hold when the workspace was deleted"
  end

  test "a teardown that Coder refuses is retried on the next pass" do
    row = environment(state: "tearing_down")
    @coder.refuse(:delete, 500, "provider down")

    assert_nothing_raised { reconcile }
    assert_equal "tearing_down", row.reload.state
    assert_empty @coder.deleted

    @coder.allow(:delete)
    reconcile

    assert_equal [ row.external_id ], @coder.deleted
  end

  test "an environment past the build timeout under a session that has ended fails and is torn down" do
    row = environment(state: "booting", boot_started_at: Time.current)
    create(:runner_session, :holding, environment: row).update_columns(state: "failed")

    reconcile(now: 14.minutes.from_now)
    assert_equal "booting", row.reload.state, "not overdue yet"

    reconcile(now: 16.minutes.from_now)

    assert_equal "tearing_down", row.reload.state
    assert_match(/did not check in within 15 min/, row.state_reason)
    assert_equal [ row.external_id ], @coder.deleted
  end

  test "an environment past the build timeout under a session that still retries is left to that session" do
    row = environment(state: "provisioning", boot_started_at: Time.current)
    create(:runner_session, :holding, environment: row)

    reconcile(now: 20.minutes.from_now)

    assert_equal "provisioning", row.reload.state
    assert_empty @coder.deleted
  end

  test "a workspace locked after its environment was gone is deleted by the sweep, and the hold goes only once it is deleted" do
    row = create(:runner_environment, :allocated, runner: @runner, state: "gone", external_id: nil)
    @coder.add("pool-late")
    @locks.acquire(workspace_name: "pool-late", workspace_id: "id-pool-late", holder: Coder::Holder.environment(row.id))

    reconcile
    assert_equal [ "pool-late" ], @coder.deleted
    assert hold_of(row), "the delete is still running: the hold stays and the workspace is not returned to the pool"

    @coder.finish_delete("pool-late")
    reconcile

    assert_nil hold_of(row)
  end

  test "a gone environment that holds nothing costs no deletion and no call to Coder" do
    create(:runner_environment, :allocated, runner: @runner, state: "gone", external_id: nil)

    counts = reconcile

    assert_equal 0, counts[:swept]
    assert_not_requested :post, %r{/builds}
  end

  test "a gone environment of a deleted runner whose integration was removed is not swept, and raises nothing" do
    row = create(:runner_environment, :allocated, runner: @runner, state: "gone", external_id: nil)
    @runner.update!(deleted_at: Time.current)
    @integration.destroy!
    assert_nil @runner.reload.integration_id
    assert_equal "gone", row.reload.state

    counts = reconcile

    assert_equal 0, counts[:errors]
    assert_equal 0, counts[:swept]
  end

  test "a manual machine that failed is left as it is" do
    manual = create(:runner, :manual, company: @company, created_by: @user)
    machine = create(:runner_environment, runner: manual, state: "failed", state_reason: "reset failed")

    reconcile

    assert_equal "failed", machine.reload.state
  end

  test "the cap limits the reconciler's own retries and sweeps in a pass, and the next pass goes on" do
    rows = Array.new(5) { environment(state: "tearing_down") }

    reconcile
    assert_equal 3, @coder.deleted.size

    reconcile
    assert_equal rows.map(&:external_id).sort, @coder.deleted.uniq.sort
  end

  test "the cap does not apply to the teardown a session's own cleanup starts" do
    rows = Array.new(5) do
      row = environment(state: "idle", last_heartbeat_at: Time.current)
      [ row, create(:runner_session, :holding, environment: row) ]
    end

    rows.each { |row, session| Runners::Interface.release!(row, session, release_context) }

    assert_equal 5, @coder.deleted.size
    assert_equal [ "tearing_down" ], rows.map { |row, _| row.reload.state }.uniq
  end

  test "a failed session ends its environment in tearing_down, never failed" do
    row = environment(state: "idle", last_heartbeat_at: Time.current)
    session = create(:runner_session, :holding, environment: row)

    Runners::Interface.release!(row, session, release_context(failed: true))

    assert_equal "tearing_down", row.reload.state
    assert_nil row.current_session_id
  end

  def held_environment(deadline: 10.minutes.from_now, **attributes)
    name = "pool-#{SecureRandom.hex(3)}"
    @coder.add(name, deadline: deadline)
    row = create(:runner_environment, :allocated, runner: @runner, state: "idle", external_id: name,
                                                  last_heartbeat_at: Time.current, **attributes)
    row.update!(current_session: create(:runner_session, environment: row, runner_environment: nil))
    row
  end

  test "a held idle environment whose deadline is near is pushed to a lease from now" do
    row = held_environment
    now = Time.current

    counts = reconcile(now: now)

    assert_equal [ [ row.external_id, now.change(usec: 0) + 60.minutes ] ], @coder.extended
    assert_equal 1, counts[:extended]
  end

  test "a held environment with time left, and an unheld, a booting and a manual one, are not pushed" do
    held_environment(deadline: 3.hours.from_now)
    unheld = environment(state: "idle", last_heartbeat_at: Time.current)
    @coder.workspaces[unheld.external_id]["latest_build"]["deadline"] = 5.minutes.from_now.utc.iso8601
    booting = environment(state: "booting", last_heartbeat_at: Time.current)
    @coder.workspaces[booting.external_id]["latest_build"]["deadline"] = 5.minutes.from_now.utc.iso8601
    held_environment(deadline: nil)

    counts = reconcile

    assert_empty @coder.extended
    assert_equal 0, counts[:extended]
  end

  test "a refused push is counted and the pass goes on" do
    held_environment
    @coder.refuse(:extend, 409, "no")
    other = held_environment

    counts = reconcile

    assert_equal 2, counts[:deadline_refused]
    assert_equal 0, counts[:errors]
    assert_equal "idle", other.reload.state
  end

  test "an integration that does not answer is asked once for the pass" do
    held_environment
    held_environment
    @coder.refuse(:extend, 500, "down")

    counts = reconcile

    assert_equal 1, counts[:deadline_unreachable]
    assert_equal 0, counts[:errors]
  end
end
