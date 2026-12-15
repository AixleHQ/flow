# frozen_string_literal: true

require "test_helper"

# A non-interactive session on a `manual` runner runs on the runner's machine
# through the op queue (DESIGN.md §5.3, §15 task 8a): the real launch
# (SessionService → admission → launch relay) and the admitted container
# phases (AdmittedPhaseActivity), with ContainerRuntime::FakeHostRunner as the
# machine's host runner. Every runtime call of the strategy is one op, and the
# hosted runtime is never asked anything.
class RunnerSessionLaunchTest < ActiveSupport::TestCase
  IMAGE = "ghcr.io/aixlehq/flow-claude-code:latest"

  setup do
    @company = create(:company, email_domain: "test.com")
    # The CLI's own screen: the op sequences below are a terminal session's.
    @user = create(:user, :admin, company: @company, session_view: "terminal")
    @project = create(:project, company: @company, owner: @user)
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    @runner = create(:runner, :manual, company: @company, created_by: @user, name: "Build farm")
    @machine = create(:runner_environment, runner: @runner, key: "aixle-r#{@runner.id}-0a1b2c3d")
    @host_runner = ContainerRuntime::FakeHostRunner.new(@machine)
    @hosted = stub_container_runtime("kubernetes")
    stub_traefik_http
    stub_container_settings
    with_scope_defaults(project: 4)
    SessionContextService.stubs(:assemble_session_context)
    mock_temporal_start
    @previous_image = Settings.agents.images[:claude_code]
    Settings.agents.images[:claude_code] = IMAGE
  end

  teardown do
    Settings.agents.images[:claude_code] = @previous_image
    @host_runner.stop
    cleanup_runtime_overrides
  end

  test "a session on a manual runner runs on its machine, one op per runtime call, and frees the machine" do
    session = launch
    admission = session.session_admission.reload

    run_phases(session, %w[pull_image create_container start_container exec])

    session.reload
    assert_equal "ready", session.state
    assert_equal @machine.id, session.runner_environment_id
    assert_equal "aixle-#{@machine.key}-#{session.id}", session.container_id
    assert_equal "ContainerRuntime::RunnerRuntime", admission.reload.runtime_kind
    assert_equal %w[container.start status write_file write_file exec], @host_runner.ops
    start = @host_runner.operations.first
    assert_equal IMAGE, start[:payload]["image"], "the image as it was given, by tag, which container.start pulls"
    assert_equal [ IMAGE ], @host_runner.machine.images
    assert_equal ContainerStrategies::AgentSessionStrategy::PROMPT_PATH, @host_runner.operations.third[:payload]["path"]
    assert_equal ContainerStrategies::AgentSessionStrategy::LAUNCH_PATH, @host_runner.operations.fourth[:payload]["path"]
    assert_equal({ "cpus" => 2.0, "memory_bytes" => 4096.megabytes, "pids_limit" => 4096 }, start[:payload]["resources"],
                 "the hosted container's limits")
    assert_equal session.id.to_s, start[:payload]["env"]["SESSION_ID"]

    cleaned = run_phase(session, "cleanup")

    assert_not cleaned.key?(:cleanup_pending), "cleanup left #{cleaned.inspect}"
    assert_equal %w[container.stop env.scrub], @host_runner.ops.last(2), "a reuse runner scrubs after a session that ended well"
    assert_equal "finished", session.reload.state
    assert_nil @machine.reload.current_session_id, "the machine is free after its scrub"
    assert admission.reload.released_at
    assert_ops_name_their_session(session)
    assert RunnerOperation.all.none?(&:deliverable?)
    assert RunnerOperation.all.all? { |op| op.encrypted_payload.nil? }, "a finished op's payload is nulled"
    assert_empty @hosted.execs, "the hosted runtime ran nothing"
    assert_empty @hosted.cleaned_sessions
  end

  test "a second session waits while the machine is busy, and takes it once the first is done" do
    first = launch
    run_phases(first, %w[pull_image create_container])
    second = launch
    run_phases(second, %w[pull_image])

    assert_equal({ "capacity_wait" => true }, run_phase(second, "create_container"))
    assert_equal 'Waiting for a free machine on runner "Build farm" (1 of 1 busy).',
                 second.session_admission.reload.last_error, "a wait reads as a wait, with no phase-failure prefix"
    assert_equal "runner_capacity", second.session_admission.wait_reason
    assert_equal "runner_capacity", second.session_admission.launch_phase
    assert_includes SessionAdmission.waiting.pluck(:id), second.session_admission.id

    run_phases(first, %w[start_container exec cleanup])
    run_phases(second, %w[create_container])

    assert_equal @machine.id, second.reload.runner_environment_id
    assert_equal second.id, @machine.reload.current_session_id
  end

  test "a session that waited and then started has no launch error left from the wait" do
    first = launch
    run_phases(first, %w[pull_image create_container])
    second = launch
    run_phases(second, %w[pull_image])
    assert_equal({ "capacity_wait" => true }, run_phase(second, "create_container"))
    assert_match(/Waiting for a free machine/, launch_error_of(second))

    run_phases(first, %w[start_container exec cleanup])
    run_phases(second, %w[create_container])

    admission = second.session_admission.reload
    assert_nil admission.last_error
    assert_nil admission.wait_reason
    assert_nil launch_error_of(second), "a session that is up does not show the wait"
  end

  test "a launch error that is not a wait's stays when the session's phases go on" do
    session = launch
    session.session_admission.update!(last_error: "Could not reach the launcher")

    run_phases(session, %w[pull_image create_container])

    assert_equal "Could not reach the launcher", launch_error_of(session)
  end

  test "a session that waited and then failed in its phase does not keep the wait's message" do
    first = launch
    run_phases(first, %w[pull_image create_container])
    second = launch
    run_phases(second, %w[pull_image])
    assert_equal({ "capacity_wait" => true }, run_phase(second, "create_container"))
    run_phases(first, %w[start_container exec cleanup])

    @host_runner.answer_with("container.start", "status" => "error",
                                                "error" => { "class" => "image_pull_failed", "message" => "pull access denied" })
    assert_raises(Temporalio::Error::ApplicationError) { run_phase(second, "create_container") }

    assert_nil launch_error_of(second)
  end

  test "a pull that fails in container.start still runs the cleanup, which resets the machine, whatever the policy, and frees it" do
    @host_runner.answer_with("container.start", "status" => "error",
                                                "error" => { "class" => "image_pull_failed", "message" => "pull access denied" })
    session = launch
    run_phases(session, %w[pull_image])

    assert_raises(Temporalio::Error::ApplicationError) { run_phase(session, "create_container") }
    admission = session.session_admission.reload
    assert_equal "runner-session-#{session.id}", admission.runtime_id, "the identity was persisted before the create"
    assert_equal session.id, @machine.reload.current_session_id
    cleaned = run_phase(session, "cleanup", error: "Could not pull the image")

    assert_not cleaned.key?(:cleanup_pending), "cleanup left #{cleaned.inspect}"
    assert_equal %w[container.stop env.reset], @host_runner.ops.last(2), "a failed session is reset even under reuse"
    assert_equal "registered", @machine.reload.state
    assert_nil @machine.current_session_id, "the machine is free again"
    assert admission.reload.released_at
  end

  # The runner runs a machine's ops one at a time, in order, so a cleanup op
  # queued behind an unfinished `container.start` would expire behind it.
  test "a stop while container.start is unanswered sends the cleanup only once the start has its answer" do
    cancellation, cancel = Temporalio::Cancellation.new
    # The session is stopped once the start is on the queue, and the runner is still pulling.
    @host_runner.answer_with("container.start") do
      cancel.call
      :none
    end
    session = launch
    run_phases(session, %w[pull_image])

    assert_raises(Temporalio::Error) { run_phase_in_activity(session, "create_container", cancellation) }
    start = RunnerOperation.find_by!(op: "container.start")
    assert start.deliverable?, "nothing answered the start"

    assert run_phase(session, "cleanup")[:cleanup_pending], "the cleanup waits for the start"
    assert_equal %w[container.start], @host_runner.ops, "nothing is queued behind the start"

    # The runner answers late: the pull ended within the start's deadline, and the container runs.
    container = @host_runner.machine.start(session.id, @host_runner.operations.first[:payload])
    Runners::Infrastructure::Operations::Queue.record_result!(start, status: "ok",
                                              data: { "container_id" => container.id, "name" => container.name })
    run_phase(session, "cleanup")

    assert_equal "container.start", @host_runner.ops.first
    assert_equal %w[container.stop env.scrub], @host_runner.ops.last(2), "the cleanup ran after the start's answer"
    assert_nil @host_runner.machine.container, "the late start's container is gone"
    @machine.reload
    assert_equal [ "registered", nil ], [ @machine.state, @machine.current_session_id ], "the machine is free"
  end

  test "a start the runner refused releases the admission at once: nothing of the create can appear later" do
    %w[container_start_failed volume_not_owned].each do |klass|
      @host_runner.answer_with("container.start", "status" => "error", "error" => { "class" => klass, "message" => "refused" })
      session = launch
      run_phases(session, %w[pull_image])

      assert_raises(Temporalio::Error::ApplicationError, klass) { run_phase(session, "create_container") }
      cleaned = run_phase(session, "cleanup")

      assert_not cleaned.key?(:cleanup_pending), "#{klass}: cleanup left #{cleaned.inspect}"
      assert session.session_admission.reload.released_at, "#{klass}: the admission is released"
      assert_nil @machine.reload.current_session_id, "#{klass}: the machine is free"
    end
  end

  test "a machine unregistered during a session stops holding it, and the session's cleanup releases its admission" do
    session = launch
    run_phases(session, %w[pull_image create_container start_container exec])
    admission = session.session_admission.reload
    runtime = ContainerRuntime.for_session(session)
    @host_runner.operations.clear

    Runners::Core::Registration.unregister!(@machine)

    assert_nil @machine.reload.current_session_id
    assert runtime.session_absent?(admission.runtime_id)
    assert_equal :missing, runtime.container_status(admission.runtime_id), "its ops answer as a container that is gone"
    cleaned = run_phase(session, "cleanup")
    assert_not cleaned.key?(:cleanup_pending), "cleanup left #{cleaned.inspect}"
    assert admission.reload.released_at
    assert_empty @host_runner.operations, "nothing is sent to a machine that left"
  end

  test "revoking a machine ends the session it holds with a message that names it, and releases its admission" do
    session = launch
    run_phases(session, %w[pull_image create_container start_container exec])
    admission = session.session_admission.reload
    @host_runner.operations.clear

    assert Runners::Core::Registration.revoke!(@machine)

    session.reload
    assert_equal "failed", session.state
    assert_equal "Machine \"#{@machine.display_name}\" of runner \"Build farm\" was revoked.", session.error_message
    assert @machine.reload.gone?
    assert_nil @machine.current_session_id
    assert @machine.credentials.all?(&:revoked?)
    cleaned = run_phase(session, "cleanup")
    assert_not cleaned.key?(:cleanup_pending), "cleanup left #{cleaned.inspect}"
    assert admission.reload.released_at, "its slot is released"
    assert_empty @host_runner.operations, "nothing is sent to a machine that was revoked"
  end

  test "a session waiting on the runner starts on another machine once the busy one is revoked" do
    first = launch
    run_phases(first, %w[pull_image create_container])
    waiting = launch
    run_phases(waiting, %w[pull_image])
    assert_equal({ "capacity_wait" => true }, run_phase(waiting, "create_container"))

    Runners::Core::Registration.revoke!(@machine)
    run_phase(first, "cleanup")
    other = create(:runner_environment, runner: @runner, key: "aixle-r#{@runner.id}-ffff0000")
    ContainerRuntime::FakeHostRunner.new(other).tap do |host|
      run_phase(waiting, "create_container")
      host.stop
    end

    assert_equal other.id, waiting.reload.runner_environment_id
    assert_equal waiting.id, other.reload.current_session_id
    assert_equal "failed", first.reload.state
  end

  test "revoking a machine that is idle, or failed, makes it gone and leaves the others alone" do
    failed = create(:runner_environment, runner: @runner)
    Runners::Adapters::Manual.new.fail!(failed, "boom")
    idle = @machine

    assert Runners::Core::Registration.revoke!(failed)
    assert Runners::Core::Registration.revoke!(idle)

    assert_equal %w[gone gone], [ failed.reload.state, idle.reload.state ]
    assert_not Runners::Core::Registration.revoke!(idle), "a machine that is gone has nothing left to revoke"
  end

  test "revoking a runner fails the session running on it and ends the one waiting for a machine" do
    running = launch
    run_phases(running, %w[pull_image create_container start_container exec])
    waiting = launch
    run_phases(waiting, %w[pull_image])
    assert_equal({ "capacity_wait" => true }, run_phase(waiting, "create_container"))

    Runners::Core::Registration.revoke_runner!(@runner)

    assert_equal "failed", running.reload.state
    assert_equal "Runner \"Build farm\" was revoked, so the session running on it ended.", running.error_message
    assert_equal "failed", waiting.reload.state
    assert_equal "Runner \"Build farm\" is revoked. Pick another runner for the session.", waiting.error_message
    assert_nil @machine.reload.current_session_id
    assert_not run_phase(running, "cleanup").key?(:cleanup_pending)
    assert running.session_admission.reload.released_at
    assert run_phase(waiting, "cleanup")
    assert waiting.session_admission.reload.released_at
  end

  test "a session that finished or was cancelled before a machine or runner Revoke keeps its outcome" do
    finished = launch
    run_phases(finished, %w[pull_image create_container start_container exec])
    finished.update_columns(state: "finished", error_message: nil)

    Runners::Core::Registration.revoke!(@machine)

    assert_equal [ "finished", nil ], [ finished.reload.state, finished.error_message ]

    other = create(:runner_environment, runner: @runner)
    cancelled = create(:runner_session, :holding, environment: other)
    cancelled.update_columns(state: "cancelled")

    Runners::Core::Registration.revoke_runner!(@runner)

    assert_equal [ "cancelled", nil ], [ cancelled.reload.state, cancelled.error_message ]
  end

  test "a session the fan-out cannot end is reported to Sentry and the others still end" do
    broken = create(:runner_session, :holding, environment: @machine)
    other_machine = create(:runner_environment, runner: @runner)
    fine = create(:runner_session, :holding, environment: other_machine)
    Sessions::Lifecycle.stubs(:fail_if).with { |s, **| s.id == broken.id }.raises(StandardError, "boom")
    Sessions::Lifecycle.stubs(:fail_if).with { |s, **| s.id == fine.id }.returns(true)
    Sentry.expects(:capture_exception).with(instance_of(StandardError), extra: { runner_id: @runner.id, session_id: broken.id }).once

    Runners::Core::Registration.revoke_runner!(@runner)

    assert_nil other_machine.reload.current_session_id
  end

  test "deleting a runner ends its sessions as a revoke does" do
    session = launch
    run_phases(session, %w[pull_image create_container start_container exec])

    Runners::Core::Registration.delete_runner!(@runner)

    assert_equal "failed", session.reload.state
    assert_nil @machine.reload.current_session_id
  end

  test "a stop between the pull and the create takes no machine, and the cleanup sends nothing" do
    session = launch
    run_phases(session, %w[pull_image])
    assert_nil @machine.reload.current_session_id, "the machine is taken in create_container"

    SessionAdmissionService.cancel!(session)
    assert_raises(Temporalio::Error::ApplicationError) { run_phase(session, "create_container") }
    cleaned = run_phase(session, "cleanup")

    assert_not cleaned.key?(:cleanup_pending), "cleanup left #{cleaned.inspect}"
    assert_empty @host_runner.operations
    assert_nil @machine.reload.current_session_id
    assert session.session_admission.reload.released_at
    assert_equal "cancelled", session.reload.state, "stopped before it was ever ready"
  end

  test "a runner with no machine fails the launch with the message that names it" do
    @machine.update!(state: :gone)

    session = launch

    assert_equal "failed", session.reload.state
    assert_equal "Runner \"Build farm\" has no machine registered. Register a machine on it, or pick another runner " \
                 "for the session.", session.error_message
    assert_empty @host_runner.operations
  end

  # Runners::Errors::NoEnvironment is raised before any op exists, so the create
  # is never dispatched: the cleanup releases the admission at once, with no
  # absence window (AdmittedPhaseActivity::NEVER_DISPATCHED).
  test "a machine lost between the launch and the create fails with the runner's message and releases the admission at once" do
    session = launch
    run_phases(session, %w[pull_image])
    Runners::Adapters::Manual.new.fail!(@machine, "lost after the launch")

    error = assert_raises(Temporalio::Error::ApplicationError) { run_phase(session, "create_container") }
    assert_includes error.message, "Runner \"Build farm\" has no machine that can take a session"
    admission = session.session_admission.reload
    assert_equal "retryable", admission.session_runtime_operations.find_by!(phase: "create_container").state,
                 "no op was dispatched, so the create pins nothing"

    cleaned = run_phase(session, "cleanup")

    assert_not cleaned.key?(:cleanup_pending), "cleanup left #{cleaned.inspect}"
    assert admission.reload.released_at, "the admission is released at once"
    assert_empty @host_runner.operations, "nothing was sent to the runner"
  end

  test "the scanners and the live log read a runner session through its machine, not the hosted runtime" do
    session = launch
    run_phases(session, %w[pull_image create_container start_container exec])
    session.update_columns(started_at: 1.hour.ago)
    @host_runner.machine.exit!(137, oom_killed: true)
    @host_runner.operations.clear

    Activities::Session::ScanDeadContainersActivity.new.run
    tail = Sessions::LiveLogReader.new(session.reload).tail(lines: 10)

    assert_equal %w[status exec], @host_runner.ops
    assert_equal :unreachable, tail.status
    assert session.reload.metadata.key?(Activities::Session::ScanDeadContainersActivity::MARKER_KEY),
           "a dead runner container is seen as dead"
    assert_empty @hosted.execs
  end

  # == A machine that stops answering (DESIGN.md §6.7) ==

  def scan = Activities::Session::ScanDeadContainersActivity.new.run

  def running_session
    session = launch
    run_phases(session, %w[pull_image create_container start_container exec])
    session.update_columns(started_at: 1.hour.ago)
    @host_runner.operations.clear
    session
  end

  test "the scan sends no status op to a machine that is not heard, and the session goes on within the grace" do
    session = running_session
    @machine.update_columns(last_heartbeat_at: 5.minutes.ago)

    result = scan

    assert_empty @host_runner.operations, "no op for a machine that is not heard"
    assert_equal 0, result[:failed]
    assert_equal "ready", session.reload.state
  end

  test "a machine back within the grace with its agent running leaves the session going, and one whose agent exited fails it as dead" do
    session = running_session
    @machine.update_columns(last_heartbeat_at: 14.minutes.ago)
    scan
    @machine.update_columns(last_heartbeat_at: Time.current)

    scan

    assert_equal "ready", session.reload.state
    assert_equal %w[status], @host_runner.ops

    @host_runner.machine.exit!(137)
    scan
    travel(Activities::Session::ScanDeadContainersActivity::CONFIRMATION_DELAY + 1.minute) do
      @machine.update_columns(last_heartbeat_at: Time.current)
      scan
    end

    assert_equal "failed", session.reload.state
    assert_match(/stopped before the session finished/, session.error_message)
  end

  test "a machine not heard for 15 minutes fails the session, which keeps its machine until the machine is heard again" do
    session = running_session
    admission = session.session_admission.reload
    @machine.update_columns(last_heartbeat_at: 16.minutes.ago)

    result = scan

    assert_equal 1, result[:failed]
    assert_equal "failed", session.reload.state
    assert_equal "Runner environment lost contact for 15 minutes.", session.error_message
    assert session.contact_lost?
    assert_equal "offline", @machine.reload.display_state

    cleaned = run_phase(session, "cleanup")

    assert cleaned[:cleanup_pending], "the cleanup waits for the machine"
    assert_empty @host_runner.operations, "nothing is sent to a machine that is away"
    assert_equal session.id, @machine.reload.current_session_id, "the machine is still held"
    assert_nil admission.reload.released_at, "the slot is kept"

    @machine.update_columns(last_heartbeat_at: Time.current)
    cleaned = run_phase(session, "cleanup")

    assert_not cleaned.key?(:cleanup_pending), "cleanup left #{cleaned.inspect}"
    assert_equal %w[container.stop env.reset], @host_runner.ops.last(2), "a failed session resets the machine"
    assert_nil @machine.reload.current_session_id
    assert_equal "idle", @machine.display_state
    assert admission.reload.released_at, "the slot comes back with the machine"
  end

  test "a session whose machine is back just before the 15 minutes are up is not failed" do
    session = running_session
    @machine.update_columns(last_heartbeat_at: 14.minutes.ago)

    assert_equal 0, scan[:failed]
    assert_equal "ready", session.reload.state
    assert_not session.contact_lost?
  end

  test "a session that is already finishing is left to finish when its machine is not heard" do
    session = running_session
    session.update_columns(state: "finishing", finishing_at: Time.current)
    @machine.update_columns(last_heartbeat_at: 1.hour.ago)

    assert_equal 0, scan[:failed]
    assert_equal "finishing", session.reload.state
  end

  test "a session left running on a revoked runner fails by the grace and its slot is released then" do
    session = running_session
    admission = session.session_admission.reload
    @runner.update_columns(status: "revoked")
    @machine.update_columns(last_heartbeat_at: 16.minutes.ago)

    assert_equal 1, scan[:failed]
    assert_equal "Runner environment lost contact for 15 minutes.", session.reload.error_message
    cleaned = run_phase(session, "cleanup", error: SessionAdmissionReconciler.cleanup_error(admission))

    assert_not cleaned.key?(:cleanup_pending), "cleanup left #{cleaned.inspect}"
    assert_empty @host_runner.operations
    assert admission.reload.released_at
    assert_equal "Runner environment lost contact for 15 minutes.", session.reload.error_message,
                 "the reconciler's cleanup must not overwrite the grace's message"
  end

  test "a hosted session in the same company stays on the hosted runtime" do
    session = with_feature(:external_runners, true, company: @company) do
      SessionService.create_and_start(user: @user, project: @project, session_type: "agent_session",
                                      agent_type: "claude_code",
                                      params: { mode: "non_interactive", initial_prompt: "do something" })
    end

    run_phases(session, %w[pull_image create_container start_container exec cleanup])

    assert_nil session.reload.runner_environment_id
    assert_empty @host_runner.operations
    assert @hosted.execs.any?
    assert_equal "finished", session.state
  end

  # Does not take Temporal's asynchronous raise, so it is the op wait's own
  # cancellation check that stops the phase.
  class PhaseProbe < Temporalio::Activity::Definition
    activity_cancel_raise false

    def execute(input)
      Activities::Container::AdmittedPhaseActivity.new.run(Hashie::Mash.new(input))
    end
  end

  private

  def launch
    with_feature(:external_runners, true, company: @company) do
      SessionService.create_and_start(user: @user, project: @project, session_type: "agent_session",
                                      agent_type: "claude_code",
                                      params: { mode: "non_interactive", initial_prompt: "do something", runner_id: @runner.id })
    end
  end

  def launch_error_of(session)
    TerminalSessionResource.new(session.reload, params: { viewer: session.user }).to_h["launchError"]
  end

  def run_phases(session, phases)
    phases.each { |phase| run_phase(session, phase) }
  end

  def run_phase(session, phase, error: nil)
    admission = session.session_admission.reload
    activity = Activities::Container::AdmittedPhaseActivity.new
    if phase == "cleanup"
      activity.run(Hashie::Mash.new(phase: phase, admission_id: admission.id, error: error))
    else
      activity.run(Hashie::Mash.new(phase: phase, admission_id: admission.id, permit_token: admission.permit_token))
    end
  end

  # Runs a phase inside an activity, whose cancellation the op wait checks.
  def run_phase_in_activity(session, phase, cancellation)
    admission = session.session_admission.reload
    info = Temporalio::Testing::ActivityEnvironment.default_info.with(started_time: Time.current, start_to_close_timeout: 600.0)
    Temporalio::Testing::ActivityEnvironment.new(info: info, cancellation: cancellation,
                                                 activity_executors: TemporalActivityHelper::EXECUTORS)
                                            .run(PhaseProbe, { phase: phase, admission_id: admission.id,
                                                               permit_token: admission.permit_token })
  end

  def assert_ops_name_their_session(session)
    RunnerOperation.order(:sequence).each do |operation|
      assert_equal session.id, operation.terminal_session_id, "#{operation.op} records the wrong session"
    end
  end
end
