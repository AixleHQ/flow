# frozen_string_literal: true

require "test_helper"

# Runners::Infrastructure::Store::Environments (docs/design/agent-runtimes/runner-layers.md
# §6.2): the one owner of an environment's state events. `apply!` is strict: an event
# the state does not allow raises and rolls back the whole call; a caller that
# tolerates a repeat checks `may_<event>?` first, inside `locked`.
class Runners::Infrastructure::Store::EnvironmentsTest < ActiveSupport::TestCase
  Environments = Runners::Infrastructure::Store::Environments

  setup do
    @runner = create(:runner, :coder)
    @environment = create(:runner_environment, :allocated, runner: @runner)
  end

  test "apply! fires the events in order under the row's lock, saves the row and answers it" do
    row = Environments.apply!(@environment, :finish_build)

    assert_equal "booting", row.state
    assert_equal "booting", @environment.reload.state
  end

  test "apply! passes the reason to the events that record one" do
    Environments.apply!(@environment, :mark_failed, :begin_teardown, reason: "the build did not finish")

    @environment.reload
    assert_equal "tearing_down", @environment.state
    assert_equal "the build did not finish", @environment.state_reason
  end

  test "an event the state does not allow raises InvalidTransition and changes nothing" do
    error = assert_raises(Runners::Errors::InvalidTransition) { Environments.apply!(@environment, :check_in) }

    assert_match(/environment #{@environment.id} cannot check in: it is provisioning/, error.message)
    assert_equal "provisioning", @environment.reload.state
  end

  test "an order of several events never half-applies" do
    assert_raises(Runners::Errors::InvalidTransition) { Environments.apply!(@environment, :finish_build, :finish_teardown) }

    assert_equal "provisioning", @environment.reload.state, "the first event is rolled back with the second"
  end

  test "a tolerant caller checks may_<event>? inside locked, so a repeat is a no-op" do
    Environments.apply!(@environment, :finish_build, :check_in)

    2.times do
      Environments.locked(@environment) do |locked|
        Environments.apply!(locked, :check_in) if locked.may_check_in?
      end
    end

    assert_equal "idle", @environment.reload.state
  end

  test "with a holder, locked and apply! act only while that session holds the row" do
    session = create(:runner_session, environment: @environment, runner_environment: nil)
    other = create(:runner_session, environment: @environment, runner_environment: nil)
    @environment.update!(current_session: session)

    assert_nil Environments.apply!(@environment, :mark_failed, reason: "late", holder: other)
    assert_equal "provisioning", @environment.reload.state

    Environments.apply!(@environment, :mark_failed, reason: "its own", holder: session)
    assert_equal [ "failed", nil ], [ @environment.reload.state, @environment.current_session_id ]
  end

  test "let_go! clears the hold, answers the environment it let go, and publishes nothing" do
    session = create(:runner_session, environment: @environment, runner_environment: nil)
    @environment.update!(current_session: session)
    ActionCable.server.pubsub.clear_messages(Runners::Infrastructure::Relay::Signals::CHANNEL)

    assert_equal @environment.id, Environments.let_go!(session)
    assert_nil Environments.let_go!(session), "nothing is held any more"

    assert_nil @environment.reload.current_session_id
    assert_empty ActionCable.server.pubsub.broadcasts(Runners::Infrastructure::Relay::Signals::CHANNEL)
  end

  test "Transactions.none_open! refuses inside a transaction and passes outside one" do
    assert_nil Runners::Infrastructure::Store::Transactions.none_open!("a step")

    RunnerEnvironment.transaction do
      assert_raises(Runners::Errors::InTransaction) { Runners::Infrastructure::Store::Transactions.none_open!("a step") }
    end
  end
end
