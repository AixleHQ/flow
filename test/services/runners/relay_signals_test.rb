# frozen_string_literal: true

require "test_helper"

# Runners::Infrastructure::Relay::Signals (docs/design/agent-runtimes/runner-relay.md §8.1): the three
# messages the platform publishes on `runner_relay` for the relay service, each at
# each of its triggers, after the commit and never on a rollback.
class Runners::RelaySignalsTest < ActiveSupport::TestCase
  setup do
    @runner = create(:runner, :manual)
    @machine = create(:runner_environment, runner: @runner)
    @pubsub = ActionCable.server.pubsub
    @pubsub.clear_messages(Runners::Infrastructure::Relay::Signals::CHANNEL)
  end

  # -- machine_session -------------------------------------------------------

  test "a session taking a machine sends machine_session with its route token and ports" do
    session = runner_session

    Runners::Core::Allocation.acquire!(session)

    assert_equal [ machine_session(@machine, session) ], signals
    assert_equal Runners::Infrastructure::Relay::Tunnel.ports(session).keys, signals.sole["ports"].keys
  end

  test "a session that keeps the machine it holds sends nothing again" do
    session = runner_session
    Runners::Core::Allocation.acquire!(session)
    clear

    Runners::Core::Allocation.acquire!(session)

    assert_empty signals
  end

  test "the machine's ports are the session's, host ports with network: host" do
    @runner.update!(config: { "container" => { "network" => "host" } })
    session = runner_session

    Runners::Core::Allocation.acquire!(session)

    assert_equal Runners::Infrastructure::Relay::Tunnel.ports(session.reload), signals.sole["ports"]
    assert_not_equal 7681, signals.sole["ports"]["tty"]
  end

  test "a session leaving the machine on release sends machine_session without a session" do
    session = held_session

    Runners::Infrastructure::Store::Environments.free!(@machine, session)

    assert_equal [ machine_session(@machine, nil) ], signals
  end

  test "a machine failed while it holds a session sends machine_session without a session" do
    session = held_session

    Runners::Adapters::Manual.new.fail!(@machine, "reset failed", holder: session)

    assert_equal [ machine_session(@machine, nil) ], signals
  end

  test "a runner's revoke sends machine_session without a session for a machine that held one" do
    held_session

    Runners::Core::Registration.revoke_runner!(@runner)

    assert_includes signals, machine_session(@machine, nil)
  end

  test "the loss of contact with a revoked runner's machine sends machine_session without a session" do
    session = held_session

    Runners::Infrastructure::Store::Environments.let_go!(session)

    assert_equal [ machine_session(@machine, nil) ], signals
    assert_nil @machine.reload.current_session_id
  end

  test "a write that changes nothing about the hold sends nothing" do
    held_session

    @machine.update!(display_name: "renamed")

    assert_empty signals
  end

  # -- machine_revoked -------------------------------------------------------

  test "an unregistered machine sends machine_revoked" do
    Runners::Core::Registration.end_registration!(@machine)

    assert_includes signals, { "type" => "machine_revoked", "environment_id" => @machine.id }
  end

  test "a Revoke of a machine sends machine_revoked" do
    assert Runners::Core::Registration.end_registration!(@machine)

    assert_equal [ { "type" => "machine_revoked", "environment_id" => @machine.id } ], signals
  end

  test "a runner's revoke sends machine_revoked for each of its machines" do
    other = create(:runner_environment, runner: @runner)

    Runners::Core::Registration.revoke_runner!(@runner)

    # The runner's revoke tells the relay at once, and each machine's own end of
    # registration tells it again (runner-coder.md §6.1): the connection closes
    # either way, so the second signal is harmless.
    revoked = signals.select { |signal| signal["type"] == "machine_revoked" }
    assert_equal [ @machine.id, other.id ].sort, revoked.map { |signal| signal["environment_id"] }.uniq.sort
  end

  # -- timing and failure ----------------------------------------------------

  test "a signal waits for the transaction to commit" do
    session = runner_session

    ActiveRecord::Base.transaction do
      Runners::Core::Allocation.acquire!(session)
      assert_empty signals, "nothing is published before the commit"
    end

    assert_equal [ machine_session(@machine, session) ], signals
  end

  test "a rolled-back transaction sends nothing" do
    session = runner_session

    ActiveRecord::Base.transaction do
      Runners::Core::Allocation.acquire!(session)
      raise ActiveRecord::Rollback
    end

    assert_empty signals
    assert_nil @machine.reload.current_session_id
  end

  test "a failed publish is logged and swallowed" do
    session = runner_session
    @pubsub.stubs(:broadcast).raises(StandardError, "redis is down")
    Rails.logger.stubs(:warn)
    Rails.logger.expects(:warn).with(regexp_matches(/RelaySignals\] machine_session signal failed: StandardError: redis is down/)).once

    assert_equal @machine, Runners::Core::Allocation.acquire!(session)
    assert_equal session.id, @machine.reload.current_session_id
  end

  private

  def runner_session
    create(:runner_session, environment: @machine, runner_environment: nil)
  end

  def held_session
    session = runner_session
    Runners::Core::Allocation.acquire!(session)
    clear
    session
  end

  def machine_session(machine, session)
    { "type" => "machine_session", "environment_id" => machine.id, "session_id" => session&.id,
      "route_token" => session&.route_token, "ports" => (Runners::Infrastructure::Relay::Tunnel.ports(session) if session) }
  end

  def signals
    @pubsub.broadcasts(Runners::Infrastructure::Relay::Signals::CHANNEL).map { |message| JSON.parse(message) }
  end

  def clear
    @pubsub.clear_messages(Runners::Infrastructure::Relay::Signals::CHANNEL)
  end
end
