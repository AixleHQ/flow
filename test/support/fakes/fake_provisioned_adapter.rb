# frozen_string_literal: true

# A provisionable runner adapter for tests, registered for the length of a test
# only (`with_fake_provisioned_adapter`): the platform makes the environment for
# the session, as `coder` will (docs/design/agent-runtimes/runner-coder.md §7.4).
# It is a subclass of Runners::Adapters::Provisioned, the base of the platform-made
# types (runner-layers.md §5.5), whose provisioning calls are scripted: the base
# gives it `advance!` and the state changes of the arm, and this class gives it what
# a type supplies. It calls nothing outside the app.
#
#   adapter = with_fake_provisioned_adapter
#   adapter.provision_results = [ :pending, :ready ]   # what the next calls answer; the last one repeats
#   adapter.before_provision = -> (environment) { … }  # runs inside the call, before it answers
#
# `calls` records each call in order, and `workspaces` the names handed out.
class FakeProvisionedAdapter < Runners::Adapters::Provisioned
  attr_accessor :provision_results, :prepare_results, :before_provision, :before_install, :install_error,
                :exhausted, :provision_error
  attr_reader :calls, :torn_down

  def self.type = "coder"

  def initialize
    super
    @calls = []
    @torn_down = []
    @provision_results = [ :pending ]
    @prepare_results = [ :ready ]
    @sequence = 0
  end

  def capabilities(_runner) = Runners::Capabilities.new(provisionable: true, rebuildable: true)

  def check_health(_runner, now: Time.current) = Health.new(status: "connected", reason: nil)

  def observe(environment, now: Time.current) = environment.heard?(now) ? :running : :unknown

  def launch_refusal(_runner, pick_from: nil) = nil

  def listed_environments(runner) = runner.environments.order(:id)

  def machine_counts(_runner) = nil

  def new_environment(_runner)
    { state: "provisioning", origin: "allocated", key: "fake-#{SecureRandom.hex(4)}" }
  end

  def advance!(environment, now: Time.current)
    @calls << [ :advance, environment.id ]
    super
  end

  # No machine yet: names one, as the integration's allocate does.
  def provision(environment)
    @calls << [ :provision, environment.id ]
    raise ContainerRuntime::CapacityError.new(exhausted, reason: Runners::Reasons::CAPACITY) if exhausted
    raise Runners::Errors::ProvisionError, provision_error if provision_error

    before_provision&.call(environment)
    @sequence += 1
    record_external_id!(environment, "workspace-#{environment.id}-#{@sequence}")
    next_result(provision_results)
  end

  def prepare(environment)
    @calls << [ :prepare, environment.id ]
    next_result(prepare_results)
  end

  # Mints the token the install would carry, as the real one does, so a step
  # that finds an unspent token knows the install began.
  def inject_bootstrap(environment)
    @calls << [ :inject_bootstrap, environment.id ]
    token = Runners::Infrastructure::Credentials::Tokens.mint_bound_registration!(environment)
    before_install&.call(environment, token)
    raise Runners::Errors::ProvisionError, install_error if install_error

    token
  end

  def release!(environment, session, context)
    @calls << [ :release, environment.id, context&.failed ]
    super
  end

  def fail!(environment, reason, holder: nil)
    @calls << [ :fail, environment.id, reason ]
    super
  end

  def end_registration!(environment, ended_by:)
    @calls << [ :end_registration, environment.id, ended_by ]
    super
  end

  def rebuild!(environment)
    @calls << [ :rebuild, environment.id ]
    super
  end

  # The machine is deleted: gone at once, unless `teardown_pending` says the
  # integration has not finished.
  def teardown!(environment)
    @calls << [ :teardown, environment.id ]
    @torn_down << environment.id
    Runners::Infrastructure::Store::Environments.locked(environment) do |locked|
      Runners::Infrastructure::Store::Environments.apply!(locked, :finish_teardown) if locked.tearing_down?
    end
  end

  private

  def next_result(results)
    results.size > 1 ? results.shift : results.first
  end
end

module FakeProvisionedAdapterHelper
  # Registers the fake as `coder`'s adapter for this test (the real registry
  # holds `manual` only until the Coder adapter exists) and answers it.
  def with_fake_provisioned_adapter
    adapter = FakeProvisionedAdapter.new
    Runners::Adapter.stubs(:for_type).returns(Runners::Adapters::Manual.new)
    Runners::Adapter.stubs(:for_type).with("coder").returns(adapter)
    adapter
  end
end

ActiveSupport::TestCase.include(FakeProvisionedAdapterHelper)

module ReleaseContextHelper
  # What RunnerRuntime#cleanup_session hands an adapter's release, for a test that
  # releases an environment without a runtime.
  def release_context(failed: false, scrub_image: "ghcr.io/aixlehq/agent-claude-code:latest", on_wait: nil)
    Runners::Adapter::ReleaseContext.new(failed: failed, scrub_image: scrub_image,
                                         deadline_at: -> { Settings.runners.lifecycle_op_timeout.to_f.seconds.from_now },
                                         on_wait: on_wait)
  end
end

ActiveSupport::TestCase.include(ReleaseContextHelper)
