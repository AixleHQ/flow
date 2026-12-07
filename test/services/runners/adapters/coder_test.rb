# frozen_string_literal: true

require "test_helper"

# Runners::Adapters::Coder (docs/design/agent-runtimes/runner-coder.md §7, §8): its hooks
# against the Coder services behind WebMock (FakeCoder) and a recording SSH (FakeCoderSsh).
class Runners::Adapters::CoderTest < ActiveSupport::TestCase
  setup do
    resolve_hosts_publicly!
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @integration = create(:integration, :coder, :active, company: @company, connected_by: @user, name: "Staging Coder")
    @coder = FakeCoder.new(@integration)
    @ssh = FakeCoderSsh.new
    exec = ->(workspace_name:, command:, timeout:, stdin_data: nil, **) {
      @ssh.exec(workspace_name: workspace_name, command: command, timeout: timeout, stdin_data: stdin_data)
    }
    @adapter = Runners::Adapters::Coder.new(
      workspaces: ->(integration) { Runners::Adapters::Coder::Workspaces.new(integration: integration, exec: exec) }
    )
    @runner = create(:runner, :coder, company: @company, created_by: @user, integration: @integration, name: "Cloud", max_environments: 3)
    @environment = create(:runner_environment, :allocated, runner: @runner)
    @previous_probe = Settings.coder.health_probe_enabled
    Settings.coder.health_probe_enabled = false
  end

  teardown do
    Settings.coder.health_probe_enabled = @previous_probe
  end

  def hold(environment = @environment) = Coder::Holder.environment(environment.id)

  # == what the type is ==

  test "it is provisionable and not rebuildable (no Rebuild until reuse and reset exist), makes a provisioning row of its own, and observes as manual does" do
    assert_equal({ provisionable: true, rebuildable: false }, @adapter.capabilities(@runner).to_h)

    attributes = @adapter.new_environment(@runner)
    assert_equal({ state: "provisioning", origin: "allocated" }, attributes.slice(:state, :origin))
    assert_match(/\Acoder-\h{8}\z/, attributes[:key])

    assert_equal :running, @adapter.observe(create(:runner_environment, :allocated, runner: @runner, last_heartbeat_at: Time.current))
    assert_equal :unknown, @adapter.observe(@environment)
    assert_equal({ busy: 0, total: 2, idle: 0 }, @adapter.machine_counts(@runner))
  end

  # == provision and prepare ==

  test "provision asks the integration for a workspace without waiting, and writes its name and starts the clock once" do
    travel_to Time.zone.local(2026, 12, 1, 10) do
      assert_equal :pending, @adapter.provision(@environment)
    end

    @environment.reload
    assert_equal @coder.created.sole, @environment.external_id
    assert_equal Time.zone.local(2026, 12, 1, 10), @environment.boot_started_at
    assert_match(/\Apool-/, @environment.external_id)
  end

  test "provision is idempotent for a retried step: the workspace it holds is continued, not created again" do
    @adapter.provision(@environment)
    name = @environment.reload.external_id

    assert_equal :pending, @adapter.provision(@environment)

    assert_equal [ name ], @coder.created
    assert_equal name, @environment.reload.external_id
  end

  test "prepare is pending while the build runs, and ready once it has finished and the agent is connected" do
    @adapter.provision(@environment)
    name = @environment.reload.external_id

    assert_equal :pending, @adapter.prepare(@environment)
    @coder.finish_build(name)
    assert_equal :ready, @adapter.prepare(@environment)
  end

  test "prepare writes another workspace's name when the integration names one, and leaves the clock where it was" do
    started = Time.zone.local(2026, 12, 1, 10)
    travel_to(started) { @adapter.provision(@environment) }
    @environment.update!(external_id: "stale-name")

    travel_to(started + 3.minutes) { @adapter.prepare(@environment) }

    @environment.reload
    assert_equal @coder.created.sole, @environment.external_id
    assert_equal started, @environment.boot_started_at
  end

  test "an integration with nothing to give is a capacity wait with its own message, and no name is written" do
    @integration.update!(settings: @integration.settings.merge("default_template" => ""))

    error = assert_raises(ContainerRuntime::CapacityError) { @adapter.provision(@environment) }

    assert_equal Runners::Reasons::CAPACITY, error.reason
    assert_match(/owns no workspaces/, error.message)
    assert_nil @environment.reload.external_id
  end

  test "a create that Coder refuses is a ProvisionError with Coder's message" do
    @coder.refuse(:create, 400, "Missing required parameter region")

    error = assert_raises(Runners::Errors::ProvisionError) { @adapter.provision(@environment) }

    assert_match(/Missing required parameter region/, error.message)
  end

  test "a workspace that failed its build is a ProvisionError" do
    @adapter.provision(@environment)
    name = @environment.reload.external_id
    @coder.workspaces.fetch(name)["latest_build"] = { "id" => "b9", "transition" => "start",
                                                      "job" => { "status" => "failed", "error" => "no capacity" } }

    error = assert_raises(Runners::Errors::ProvisionError) { @adapter.prepare(@environment) }

    assert_match(/failed/, error.message)
  end

  # == inject_bootstrap ==

  def ready_workspace
    @adapter.provision(@environment)
    name = @environment.reload.external_id
    @coder.finish_build(name)
    @adapter.prepare(@environment)
    name
  end

  test "the checks run first, then the install pipes the script to sh with a token bound to the environment" do
    name = ready_workspace

    @adapter.inject_bootstrap(@environment)

    assert_equal 1, @ssh.checks.size
    assert_includes @ssh.checks.sole[:command], "systemd-detect-virt"
    install = @ssh.installs.sole
    assert_equal name, install[:workspace_name]
    assert_equal Settings.runners.install_timeout, install[:timeout]
    assert_match(/\Aif \[ "\$\(id -u\)" -eq 0 \]; then sh -s -- --token \S+ --name #{name}; else sudo -n sh -s -- --token \S+ --name #{name}; fi\z/,
                 install[:command])
    assert_includes install[:stdin_data], "aixle-runner"
    token = RunnerCredential.where(runner_environment: @environment, kind: "registration").sole
    assert_nil token.used_at
    assert_equal 1, RunnerCredential.where(runner_environment: @environment, kind: "registration").count
  end

  test "the install passes --host-sessions to a runner whose machines host sessions, and to no other" do
    ready_workspace
    Runners::HostMode.stubs(:install?).with(@runner).returns(true)

    @adapter.inject_bootstrap(@environment)

    assert_includes @ssh.installs.sole[:command], " --host-sessions;"
  end

  test "the install of a container runner has no --host-sessions" do
    ready_workspace

    @adapter.inject_bootstrap(@environment)

    assert_not_includes @ssh.installs.sole[:command], "--host-sessions"
  end

  { 20 => /container or a pod/, 21 => /neither root nor passwordless sudo/, 22 => /no systemd/ }.each do |code, message|
    test "a workspace whose checks exit #{code} is refused with a message for people, before a token is minted" do
      ready_workspace
      @ssh.answer("systemd-detect-virt", { exit_code: code, stdout: "", stderr: "", truncated: false })

      error = assert_raises(Runners::Errors::ProvisionError) { @adapter.inject_bootstrap(@environment) }

      assert_match message, error.message
      assert_empty @ssh.installs
      assert_empty RunnerCredential.where(runner_environment: @environment, kind: "registration")
    end
  end

  test "an install that fails keeps the script's own message and never the token" do
    ready_workspace
    @ssh.answer("sh -s --") do |command|
      { exit_code: 1, stdout: "", truncated: false,
        stderr: "aixle-runner install: the SHA-256 of the download does not match the one this platform pins (#{command[/--token (\S+)/, 1]})" }
    end

    error = assert_raises(Runners::Errors::ProvisionError) { @adapter.inject_bootstrap(@environment) }

    assert_match(/SHA-256 of the download does not match/, error.message)
    assert_no_match(/--token|rnr_/, error.message)
    assert_not_includes error.message, @ssh.installs.sole[:command][/--token (\S+)/, 1]
  end

  test "an install slower than install_timeout fails with the timeout in the message" do
    name = ready_workspace
    @ssh.answer("sh -s --", { exit_code: 124, stdout: "", stderr: "timed out", truncated: false })

    error = assert_raises(Runners::Errors::ProvisionError) { @adapter.inject_bootstrap(@environment) }

    assert_equal "The install on workspace #{name} did not finish within #{Settings.runners.install_timeout} s", error.message
  end

  test "an interrupted call fails the attempt as interrupted" do
    name = ready_workspace
    @ssh.answer("sh -s --") { raise Coder::Errors::CommandError, "connection reset" }

    error = assert_raises(Runners::Errors::ProvisionError) { @adapter.inject_bootstrap(@environment) }

    assert_equal "The install on workspace #{name} was interrupted: connection reset", error.message
  end

  # == teardown ==

  test "teardown deletes the workspace the environment holds, and ends the environment once Coder says it is gone" do
    name = ready_workspace
    @adapter.fail!(@environment, "its own failure")

    assert_equal :pending, @adapter.teardown!(@environment)
    assert_equal [ name ], @coder.deleted
    assert_equal "tearing_down", @environment.reload.state

    assert_equal :pending, @adapter.teardown!(@environment), "the delete build is still running"
    assert_equal [ name ], @coder.deleted

    @coder.finish_delete(name)
    assert_equal :gone, @adapter.teardown!(@environment)
    assert_equal "gone", @environment.reload.state
    assert_equal :gone, @adapter.teardown!(@environment), "idempotent"
  end

  test "a delete that Coder refuses leaves the environment tearing down, for the reconciler to retry" do
    ready_workspace
    @adapter.fail!(@environment, "its own failure")
    @coder.refuse(:delete, 500, "provider down")

    assert_equal :pending, @adapter.teardown!(@environment)
    assert_equal "tearing_down", @environment.reload.state

    @coder.allow(:delete)
    assert_equal :pending, @adapter.teardown!(@environment)
    assert_equal 1, @coder.deleted.size
  end

  test "an environment that holds no workspace is gone at once" do
    @adapter.fail!(@environment, "its own failure")

    assert_equal :gone, @adapter.teardown!(@environment)
    assert_equal "gone", @environment.reload.state
  end

  # == check_health ==

  def verify_stub(status: 200)
    stub_request(:get, "#{@integration.coder_url}/api/v2/users/me")
      .to_return(status: status, body: { id: "u1", username: "svc", email: "svc@example.com" }.to_json,
                 headers: { "Content-Type" => "application/json" })
  end

  test "an inactive or errored integration makes the runner unreachable, naming it, with no call to Coder" do
    @integration.update!(status: :inactive)
    health = @adapter.check_health(@runner)
    assert_equal "unreachable", health.status
    assert_equal 'Coder integration "Staging Coder" is inactive. Reconnect it, or pick another runner.', health.reason

    @integration.update!(status: :error, settings: @integration.settings.merge("error" => "token revoked"))
    assert_equal 'Coder integration "Staging Coder" is in error: token revoked. Reconnect it, or pick another runner.',
                 @adapter.check_health(@runner).reason
    assert_not_requested :get, "#{@integration.coder_url}/api/v2/users/me"
  end

  test "an accepted token is connected, and Coder is asked at most every five minutes" do
    request = verify_stub
    start = Time.zone.local(2026, 12, 1, 10)

    travel_to(start) { assert_equal "connected", @adapter.check_health(@runner).status }
    travel_to(start + 4.minutes) { assert_equal "connected", @adapter.check_health(@runner.reload).status }
    assert_requested request, times: 1

    travel_to(start + 6.minutes) { @adapter.check_health(@runner.reload) }
    assert_requested request, times: 2
  end

  test "a token Coder refuses marks the integration in error and the runner unreachable" do
    verify_stub(status: 401)

    health = @adapter.check_health(@runner)

    assert_equal "unreachable", health.status
    assert_predicate @integration.reload, :error?
    assert_match(/Staging Coder/, health.reason)
  end

  test "a Coder that does not answer makes the runner unreachable with the reason, and the integration stays as it is" do
    verify_stub(status: 502)

    health = @adapter.check_health(@runner)

    assert_equal "unreachable", health.status
    assert_match(/\ACoder cannot be reached/, health.reason)
    assert_predicate @integration.reload, :active?
  end

  test "an unreachable runner refuses a launch with the reason, and a degraded one does not" do
    assert_nil @adapter.launch_refusal(@runner)

    @runner.update_columns(status: "unreachable", status_reason: 'Coder integration "Staging Coder" is inactive.')
    refusal = @adapter.launch_refusal(@runner)

    assert_equal Runners::Reasons::UNREACHABLE, refusal.reason
    assert_equal 'Runner "Cloud" is unreachable: Coder integration "Staging Coder" is inactive.', refusal.message

    @runner.update_columns(status: "degraded")
    assert_nil @adapter.launch_refusal(@runner)
  end

  test "a host runner is refused a launch while the runner the platform installs is older than the host protocol" do
    Runners::HostMode.stubs(:install?).with(@runner).returns(true)
    pins = ->(recommended) { Runners::Infrastructure::Gateway::Release::Pins.new(protocol_supported: [ 1 ], min_version: nil, recommended_version: recommended, download_url: "", binaries: {}) }

    Runners::Infrastructure::Gateway::Release.stubs(:pins).returns(pins.call(Runners::Infrastructure::Gateway::Version.parse("0.6.1")))
    refusal = @adapter.launch_refusal(@runner)

    assert_equal Runners::Reasons::UNAVAILABLE, refusal.reason
    assert_equal 'Runner "Cloud" hosts sessions on the machine, which needs aixle-runner 0.7.0 or later. The platform installs 0.6.1.', refusal.message

    Runners::Infrastructure::Gateway::Release.stubs(:pins).returns(pins.call(nil))
    assert_match(/The platform installs no runner version\./, @adapter.launch_refusal(@runner).message)

    Runners::Infrastructure::Gateway::Release.stubs(:pins).returns(pins.call(Runners::Infrastructure::Gateway::Version.parse("0.7.0")))
    assert_nil @adapter.launch_refusal(@runner)
  end

  test "a container runner is not refused for its runner's version, and no runner is a host runner before row 20f" do
    Runners::Infrastructure::Gateway::Release.stubs(:pins).never

    assert_nil @adapter.launch_refusal(@runner)
    assert_not Runners::HostMode.install?(@runner)
  end

  test "an operator cannot register a machine on it" do
    error = assert_raises(Runners::Infrastructure::Credentials::Refused) { @adapter.issue_registration!(@runner) }

    assert_equal "runner_not_manual", error.reason
  end
end
