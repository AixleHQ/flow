# frozen_string_literal: true

require "test_helper"

# Sessions on a `coder` runner (docs/design/agent-runtimes/runner-coder.md §5, §9, §10, §11):
# the real launch and the admitted container phases, the real Coder adapter and services,
# Coder behind WebMock (FakeCoder) and the SSH calls recorded (FakeCoderSsh). The runner
# `aixle-runner` that the install would start on the workspace is played by the test: it
# registers by checking the environment in.
class RunnerCoderSessionTest < ActiveSupport::TestCase
  setup do
    resolve_hosts_publicly!
    @company = create(:company, email_domain: "test.com")
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    @integration = create(:integration, :coder, :active, company: @company, connected_by: @user)
    @coder = FakeCoder.new(@integration)
    @ssh = FakeCoderSsh.new
    Coder::Infrastructure::SshRunner.stubs(:new).returns(@ssh)
    @runner = create(:runner, :coder, company: @company, created_by: @user, integration: @integration, name: "Cloud farm", max_environments: 2)
    @hosted = stub_container_runtime("kubernetes")
    stub_traefik_http
    stub_container_settings
    with_scope_defaults(project: 4)
    SessionContextService.stubs(:assemble_session_context)
    mock_temporal_start
    @previous_probe = Settings.coder.health_probe_enabled
    Settings.coder.health_probe_enabled = false
    @host_runners = []
    @hosts = {}
  end

  teardown do
    Settings.coder.health_probe_enabled = @previous_probe
    @host_runners.each(&:stop)
    cleanup_runtime_overrides
  end

  test "a session builds its workspace, installs the runner, starts once it checks in, and ends with the workspace deleted" do
    session = launch
    run_phases(session, %w[pull_image])

    assert_equal({ "capacity_wait" => true }, run_phase(session, "create_container"))
    admission = session.session_admission.reload
    assert_equal "runner_provisioning", admission.wait_reason
    environment = machine
    assert_equal "provisioning", environment.state
    assert_equal @coder.created.sole, environment.external_id

    @coder.finish_build(environment.external_id)
    assert_equal({ "capacity_wait" => true }, run_phase(session, "create_container"))
    assert_equal "booting", environment.reload.state
    assert_equal 1, @ssh.installs.size

    check_in(environment)
    host = @hosts.fetch(environment.id)
    run_phases(session, %w[create_container start_container])

    assert_equal environment.id, session.reload.runner_environment_id
    assert_equal "container.start", host.ops.first
    cleaned = run_phase(session, "cleanup")

    assert_not cleaned.key?(:cleanup_pending), "cleanup left #{cleaned.inspect}"
    assert_equal "tearing_down", environment.reload.state, "the teardown starts at once, with no scrub"
    assert_not_includes host.ops, "env.scrub"
    assert_equal [ environment.external_id ], @coder.deleted
    assert admission.reload.released_at

    @coder.finish_delete(environment.external_id)
    Runners::Interface.reconcile!

    assert_equal "gone", environment.reload.state
    assert_equal 0, RunnerEnvironment.where(runner: @runner).not_gone.count
  end

  test "a host-mode session starts with host.start, and once a fresh session ends the environment's credential is refused" do
    @runner.update!(config: { "execution_mode" => "host" })
    session = launch
    run_phases(session, %w[pull_image])
    run_phase(session, "create_container")
    environment = machine
    @coder.finish_build(environment.external_id)
    run_phase(session, "create_container")
    check_in(environment)
    credentials = Runners::Infrastructure::Credentials::Tokens.issue_pair!(environment)
    assert Runners::Interface.usable_credential(credentials.access_token, kind: :access)

    run_phases(session, %w[create_container start_container])

    assert_equal "host.start", @hosts.fetch(environment.id).ops.first
    assert_not_includes @hosts.fetch(environment.id).ops, "container.start"
    run_phase(session, "cleanup")

    assert_equal "tearing_down", environment.reload.state
    assert_nil Runners::Interface.usable_credential(credentials.access_token, kind: :access)
    assert_nil Runners::Interface.refreshable_credential(credentials.refresh_token)
  end

  test "two sessions run in parallel on two workspaces, and a third waits for capacity" do
    sessions = Array.new(3) { launch }
    sessions.each { |session| run_phases(session, %w[pull_image]) }

    sessions.first(2).each { |session| assert_equal({ "capacity_wait" => true }, run_phase(session, "create_container")) }
    assert_equal({ "capacity_wait" => true }, run_phase(sessions.last, "create_container"))

    assert_equal 2, @coder.created.size
    admission = sessions.last.session_admission.reload
    assert_equal "runner_capacity", admission.wait_reason
    assert_match(/at its limit of 2 environments/, admission.last_error)
    assert_equal 2, RunnerEnvironment.where(runner: @runner).count
  end

  test "a session cancelled while its workspace is building has it deleted, and its environment ends gone" do
    session = launch
    run_phases(session, %w[pull_image create_container])
    environment = machine

    Sessions::Lifecycle.cancel(session)
    run_phase(session, "cleanup")

    assert_equal "tearing_down", environment.reload.state
    assert_equal [ environment.external_id ], @coder.deleted
    @coder.finish_delete(environment.external_id)
    Runners::Interface.reconcile!
    assert_equal "gone", environment.reload.state
    assert_equal 0, Integration.find(@integration.id).integration_data.where("key LIKE 'coder:workspace_lock:%'").count
  end

  test "a session cancelled while the runner is booting has its workspace deleted" do
    session = launch
    run_phases(session, %w[pull_image create_container])
    environment = machine
    @coder.finish_build(environment.external_id)
    run_phase(session, "create_container")
    assert_equal "booting", environment.reload.state

    Sessions::Lifecycle.cancel(session)
    run_phase(session, "cleanup")

    assert_equal "tearing_down", environment.reload.state
    assert_equal [ environment.external_id ], @coder.deleted
    assert_nil environment.current_session_id
  end

  test "a workspace locked by an allocate that was in flight when the session was cancelled is deleted by the sweep, not released to the pool" do
    session = launch
    run_phases(session, %w[pull_image create_container])
    environment = machine
    Sessions::Lifecycle.cancel(session)
    run_phase(session, "cleanup")
    @coder.finish_delete(environment.external_id)
    Runners::Interface.reconcile!
    assert_equal "gone", environment.reload.state

    # The allocate that was still in flight locks a workspace for the environment, late.
    Coder::Interface.allocate(integration: @integration, holder: Coder::Holder.environment(environment.id), wait: false)
    late = @coder.workspaces.keys.last
    @coder.deleted.clear

    Runners::Interface.reconcile!
    assert_equal [ late ], @coder.deleted

    @coder.finish_delete(late)
    Runners::Interface.reconcile!
    assert_nil Coder::Infrastructure::LockService.new(@integration).held_by(holder: Coder::Holder.environment(environment.id))
  end

  test "a workspace that is not ready within the build timeout fails the session with a diagnosis and is deleted" do
    session = launch
    run_phases(session, %w[pull_image create_container])
    environment = machine

    travel_to 16.minutes.from_now do
      error = assert_raises(Temporalio::Error::ApplicationError) { run_phase(session, "create_container") }
      assert_includes error.message, "was not ready within 15 min"
      assert_equal "failed", environment.reload.state

      run_phase(session, "cleanup", error: error.message)
      Runners::Interface.reconcile!
    end

    assert_equal "tearing_down", environment.reload.state
    assert_equal [ environment.external_id ], @coder.deleted
  end

  test "a silent environment fails its session after the grace, and its cleanup tears it down" do
    session = launch
    run_phases(session, %w[pull_image create_container])
    environment = machine
    @coder.finish_build(environment.external_id)
    run_phase(session, "create_container")
    check_in(environment)
    environment.update_columns(last_heartbeat_at: Time.current)
    run_phases(session, %w[create_container start_container])
    environment.update_columns(last_heartbeat_at: 20.minutes.ago)

    assert_equal :failed, Runners::Interface.scan_contact!(session.reload)
    assert_equal "failed", session.reload.state

    run_phase(session, "cleanup", error: Runners::Core::Allocation::CONTACT_LOST_MESSAGE)

    assert_equal "tearing_down", environment.reload.state, "a session's outcome never fails its environment"
    assert_equal [ environment.external_id ], @coder.deleted
  end

  test "a machine being deleted holds no admission slot, but counts toward the runner's environments until it is gone" do
    first = launch
    run_phases(first, %w[pull_image create_container])
    first_environment = machine
    second = launch
    run_phases(second, %w[pull_image create_container])

    Sessions::Lifecycle.cancel(first)
    run_phase(first, "cleanup")
    assert first.session_admission.reload.released_at, "the slot is free while its machine is being deleted"
    assert_equal "tearing_down", first_environment.reload.state

    third = launch
    run_phases(third, %w[pull_image])
    assert_equal({ "capacity_wait" => true }, run_phase(third, "create_container"))
    assert_equal "runner_capacity", third.session_admission.reload.wait_reason

    @coder.finish_delete(first_environment.external_id)
    Runners::Interface.reconcile!
    assert_equal({ "capacity_wait" => true }, run_phase(third, "create_container"))
    assert_equal "runner_provisioning", third.session_admission.reload.wait_reason
    assert_equal 3, RunnerEnvironment.where(runner: @runner).count
  end

  test "a runner that is revoked deletes the workspaces of its environments" do
    session = launch
    run_phases(session, %w[pull_image create_container])
    environment = machine

    Runners::Interface.revoke_runner!(@runner)

    assert_equal "tearing_down", environment.reload.state
    assert_equal [ environment.external_id ], @coder.deleted
    assert_equal "failed", session.reload.state
  end

  test "a coder runner can be created, and a session resolves its adapter" do
    stub_request(:get, "#{@integration.coder_url}/api/v2/users/me")
      .to_return(status: 200, body: { id: "u1", username: "svc", email: "svc@example.com" }.to_json,
                 headers: { "Content-Type" => "application/json" })
    runner = build(:runner, :coder, company: @company, created_by: @user, integration: @integration, name: "New")

    assert Runners::Interface.save_runner(runner)
    assert_equal "connected", runner.reload.status
    assert_instance_of Runners::Adapters::Coder, Runners::Adapter.for(@runner)
  end

  private

  def launch
    with_feature(:external_runners, true, company: @company) do
      SessionService.create_and_start(user: @user, project: @project, session_type: "agent_session",
                                      agent_type: "claude_code",
                                      params: { mode: "non_interactive", initial_prompt: "do something", runner_id: @runner.id })
    end
  end

  def run_phases(session, phases) = phases.each { |phase| run_phase(session, phase) }

  def run_phase(session, phase, error: nil)
    admission = session.session_admission.reload
    activity = Activities::Container::AdmittedPhaseActivity.new
    if phase == "cleanup"
      activity.run(Hashie::Mash.new(phase: phase, admission_id: admission.id, error: error))
    else
      activity.run(Hashie::Mash.new(phase: phase, admission_id: admission.id, permit_token: admission.permit_token))
    end
  end

  # What `aixle-runner` does on the workspace once installed: it registers, fills the row,
  # and checks in.
  def check_in(environment)
    environment.update!(display_name: environment.external_id, last_heartbeat_at: Time.current)
    adapter = Runners::Adapter.for(@runner)
    environment.reload
    Runners::Infrastructure::Store::Environments.locked(environment) do |locked|
      Runners::Infrastructure::Store::Environments.apply!(locked, :finish_build) if locked.provisioning?
    end
    adapter.check_in!(environment)
    assert_equal "idle", environment.reload.state
  end

  # The environment the runner's only session made, with the host runner that answers the ops
  # sent to it, as `aixle-runner` on the workspace would.
  def machine
    environment = RunnerEnvironment.where(runner: @runner).sole
    @hosts[environment.id] ||= ContainerRuntime::FakeHostRunner.new(environment).tap { |host| @host_runners << host }
    environment
  end
end
