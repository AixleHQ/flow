# frozen_string_literal: true

require "test_helper"

# The adapter interface (docs/design/agent-runtimes/runner-layers.md §5.2, §7.2), for
# Runners::Adapters::Manual and the test's provisioned adapter (a subclass of
# Runners::Adapters::Provisioned): every method is implemented; an in-tx method runs
# inside a caller's transaction and does no IO; an outside method refuses to run inside
# one; `fail!`, `end_registration!` and `teardown!` may be called twice.
class Runners::AdapterContractTest < ActiveSupport::TestCase
  INTERFACE = Runners::Adapter.public_instance_methods(false) - %i[type config_schema] - Runners::Adapter::SHARED_METHODS
  OUTSIDE = %i[release! settle_abandoned!].freeze

  def manual
    runner = create(:runner, :manual)
    environment = create(:runner_environment, runner: runner, last_heartbeat_at: Time.current)
    [ Runners::Adapters::Manual.new, runner, environment ]
  end

  def provisioned
    adapter = with_fake_provisioned_adapter
    runner = create(:runner, :coder)
    environment = create(:runner_environment, :allocated, runner: runner, state: "idle", last_heartbeat_at: Time.current)
    [ adapter, runner, environment ]
  end

  { "manual" => :manual, "provisioned" => :provisioned }.each do |name, build|
    test "#{name}: every method of the interface is implemented" do
      adapter, = send(build)

      assert_empty INTERFACE.select { |method| adapter.class.instance_method(method).owner == Runners::Adapter }
    end

    test "#{name}: the in-tx methods run inside a caller's transaction and do no IO" do
      adapter, runner, environment = send(build)
      refuse_io!

      RunnerEnvironment.transaction do
        adapter.capabilities(runner)
        adapter.launch_refusal(runner)
        adapter.listed_environments(runner).to_a
        adapter.machine_counts(runner)
        adapter.cleanup_waits_for_unheard?(environment)
        adapter.new_environment(runner)
        adapter.check_in!(environment)
        assert_raises(ContainerRuntime::CapacityError, Runners::Errors::NoEnvironment) do
          adapter.wait_for_environment!(runner, create(:runner_session, environment: environment, runner_environment: nil))
        end
        adapter.fail!(environment, "its own failure")
        adapter.end_registration!(environment, ended_by: RunnerEnvironmentStateMachine::REVOKED)
      end
    end

    test "#{name}: the outside methods refuse to run inside a transaction" do
      adapter, _runner, environment = send(build)
      session = create(:runner_session, environment: environment, runner_environment: nil)

      RunnerEnvironment.transaction do
        assert_raises(Runners::Errors::InTransaction) { adapter.release!(environment, session, release_context) }
        assert_raises(Runners::Errors::InTransaction) { adapter.settle_abandoned!(environment.id) }
      end
    end

    test "#{name}: fail!, end_registration! and teardown! may be called twice" do
      adapter, _runner, environment = send(build)

      2.times { adapter.fail!(environment, "its own failure") }
      2.times { adapter.teardown!(environment) }
      2.times { adapter.end_registration!(environment, ended_by: RunnerEnvironmentStateMachine::REVOKED) }

      assert environment.reload.out_of_service?
    end
  end

  test "manual: the answers of §7.4" do
    adapter, runner, environment = manual

    assert_equal({ provisionable: false, rebuildable: false }, adapter.capabilities(runner).to_h)
    assert_nil adapter.new_environment(runner)
    assert_equal :ready, adapter.advance!(environment)
    assert adapter.cleanup_waits_for_unheard?(environment)
    assert_nil adapter.lock_registration_target!(RunnerCredential.new)
    assert_raises(Runners::Errors::UnsupportedOperation) { adapter.rebuild!(environment) }
    assert_nil adapter.teardown!(environment)
  end

  test "provisioned: no operator token, and the advance refuses to run inside a transaction" do
    adapter, runner, environment = provisioned

    error = assert_raises(Runners::Infrastructure::Credentials::Refused) { adapter.issue_registration!(runner) }
    assert_equal "runner_not_manual", error.reason
    assert_not adapter.cleanup_waits_for_unheard?(environment)
    RunnerEnvironment.transaction do
      assert_raises(Runners::Errors::InTransaction) { adapter.advance!(environment) }
    end
  end

  test "manual: keep_alive! does nothing" do
    adapter, _, environment = manual

    assert_nil adapter.keep_alive!(environment)
  end

  private

  def refuse_io!
    Runners::Infrastructure::Relay::Signals.expects(:machine_session).never
    Runners::Infrastructure::Relay::Signals.expects(:machine_revoked).never
    Runners::Infrastructure::Operations::Queue.expects(:wake).never
    Runners::Infrastructure::Operations::Run.expects(:call).never
  end
end
