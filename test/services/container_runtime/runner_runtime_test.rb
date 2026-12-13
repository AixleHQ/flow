# frozen_string_literal: true

require "test_helper"

# ContainerRuntime::RunnerRuntime (DESIGN.md §5.3, §15 row 8): one runtime call
# is one op on the session's machine's queue, a session op names its session in
# the envelope, and an op that fails answers as the hosted runtime answers.
# One runtime serves any session: each call finds its session from its own
# argument. FakeHostRunner (test/support/fakes/fake_host_runner.rb) answers the
# ops.
class ContainerRuntime::RunnerRuntimeTest < ActiveSupport::TestCase
  include PresigningCacheHelper

  IMAGE = "ghcr.io/aixlehq/flow-claude-code:latest"

  setup do
    use_presigning_cache
    @runner = create(:runner, :manual, config: { "container" => { "network" => "host", "workspace_volume" => false,
                                                                  "resources" => { "cpus" => 2, "memory" => "8Gi" },
                                                                  "cache_mounts" => [ { "name" => "pip", "target" => "/home/agent/.cache/pip" } ] } })
    @environment = create(:runner_environment, runner: @runner, key: "aixle-r9-0a1b2c3d")
    @session = create(:runner_session, environment: @environment, runner_environment: nil)
    @host_runner = ContainerRuntime::FakeHostRunner.new(@environment)
    @runtime = ContainerRuntime::RunnerRuntime.new
    @identity = @runtime.session_identity(@session)
    ContainerRuntime::FakeHostRunner.identify!(@session, @identity)
  end

  teardown do
    @host_fake&.stop
    @host_runner.stop
    restore_cache_storage
  end

  test "pull_image does nothing, as on Kubernetes: the runner pulls in container.start" do
    result = @runtime.pull_image(IMAGE)

    assert_equal({ status: :skipped, image: IMAGE, duration_seconds: 0 }, result)
    assert_empty @host_runner.operations
    assert_nil @environment.reload.current_session_id, "no machine is taken before the create"
    assert_equal "runner-session-#{@session.id}", @identity
  end

  test "without network: host, container.start sends the sidecar's port from Settings" do
    @runner.update!(config: @runner.config.deep_merge("container" => { "network" => "bridge" }))
    Settings.runners.stubs(:proxy).returns(Hashie::Mash.new(port: 7800, host_port_base: 20_000, host_port_span: 10_000))

    @runtime.create_container(spec)

    assert_equal 7800, @host_runner.operations.sole[:payload]["proxy_port"]
  end

  test "container.start never carries a null: an absent value is left out" do
    has_null = lambda do |value|
      case value
      when Hash then value.values.any?(&has_null)
      when Array then value.any?(&has_null)
      else value.nil?
      end
    end
    configs = [
      {},
      { "container" => { "home_mount" => { "path" => "/home/agent" }, "extra_mounts" => [ { "source" => "/srv", "target" => "/mnt/srv" } ],
                         "cache_mounts" => [ { "host_path" => "/var/cache/x", "target" => "/x" } ],
                         "acknowledged_writable_mounts" => [ "/x" ] } }
    ]
    configs.each do |config|
      @runner.update!(config: config)

      payload = Runners::Interface.session_start_request(@session.reload, spec).payload

      assert_not has_null.call(payload), "#{config.inspect} sent a null: #{payload.inspect}"
    end
  end

  test "container.start carries the bridge session's tunnel ports, and no port variable" do
    @runner.update!(config: @runner.config.deep_merge("container" => { "network" => "bridge" }))

    @runtime.create_container(spec(env_vars: [ "TTYD_PORT=7681" ]))

    payload = @host_runner.operations.sole[:payload]
    assert_equal({ "ports" => { "tty" => 7681, "view" => 7682, "fs" => 4040, "upload" => 4041, "ide" => 8443 } }, payload["tunnel"])
    assert_equal({ "TTYD_PORT" => "7681" }, payload["env"])
  end

  test "with network: host and the tunnel off, the strategy's port variables are left as they are" do
    @runtime.create_container(spec(env_vars: [ "TTYD_PORT=7681", "VIEW_PORT=7682", "WATCHER_PORT=4040" ]))

    off = @host_runner.operations.sole[:payload]
    assert_equal({ "TTYD_PORT" => "7681", "VIEW_PORT" => "7682", "WATCHER_PORT" => "4040" }, off["env"])
    assert_equal 5, off["tunnel"]["ports"].values.uniq.size
  end

  test "with network: host and the tunnel on, the port variables are the session's tunnel ports" do
    Settings.runners.relay.stubs(:ticket_key).returns("a-ticket-key-of-32-characters-xx")
    Runners::Infrastructure::Relay::TunnelTicket.stubs(:mode).returns("session")

    @runtime.create_container(spec(env_vars: [ "TTYD_PORT=7681", "SESSION_ID=#{@session.id}" ]))

    payload = @host_runner.operations.sole[:payload]
    ports = payload["tunnel"]["ports"]
    assert_equal({ "TTYD_PORT" => ports["tty"].to_s, "SESSION_ID" => @session.id.to_s, "VIEW_PORT" => ports["view"].to_s,
                   "WATCHER_PORT" => ports["fs"].to_s, "UPLOAD_PORT" => ports["upload"].to_s,
                   "VSCODE_PORT" => ports["ide"].to_s }, payload["env"])
    assert_not_equal 7681, ports["tty"]
  end

  # == host execution mode (runner-host-mode.md §5.1) ==

  test "a host runner's session starts with host.start, carrying the host payload, and ends with host.stop" do
    host = start_host_session
    payload = host_runner.operations.sole[:payload]

    assert_equal "host.start", host_runner.ops.sole
    ports = Runners::Infrastructure::Gateway::HostMode.ports(host)
    assert_equal ports["tunnel"], payload.dig("tunnel", "ports")
    assert_equal ports["proxy"], payload["proxy_port"]
    assert_equal ports["mitm"], payload["mitm_port"]
    assert_not payload.key?("uid")
    assert_not payload.key?("mounts"), "what is container-only is not sent"

    @runtime.cleanup_session(@host_handle)

    assert_equal %w[host.start host.stop], host_runner.ops
  end

  test "a host runner's runtime hides the pane's shell and the machine's path of a file the session wrote" do
    host = start_host_session

    assert_equal "/opt/aixle/host-bin/host-shell", @runtime.pane_shell(host)
    assert_equal '"${AIXLE_HOST_ROOT:-/host}"/tmp/.aixle-prompt', @runtime.exec_path(host, "/tmp/.aixle-prompt")
  end

  test "a container runner's runtime runs the pane's process in bash and reads a file where it was written" do
    assert_equal "bash", @runtime.pane_shell(@session)
    assert_equal "/tmp/.aixle-prompt", @runtime.exec_path(@session, "/tmp/.aixle-prompt")
  end

  test "a start request carries the op, the payload and the session's container name, in either mode" do
    held = create(:runner_session, :holding, environment: create(:runner_environment, runner: @runner, state: :idle))
    container = Runners::Interface.session_start_request(held, spec(session: held))
    host_session = start_host_session
    host = Runners::Interface.session_start_request(host_session, spec(session: host_session))

    assert_equal "container.start", container.op
    assert_equal "aixle-#{RunnerEnvironment.held_by(held).key}-#{held.id}", container.container_name
    assert_equal "host.start", host.op
    assert_equal Runners::Interface.session_container_name(host_session), host.container_name
    assert_not host.payload.key?("mounts")
  end

  # B1 and B2 of #344: on a host-mode runner the CLI could not create its own state under its
  # home (Cursor: EACCES on ~/.cursor/sandbox-policies; claude_code: transcript writes). The
  # runner gives a directory it creates under the recorded home (host.start's `home`) to the
  # owner of the file written into it, and leaves it root's when the file is root's. This
  # replays the ops of a start, host.start and then the credential's write_file calls, in order,
  # against that rule (runner/internal/host/files.go makeParents).
  {
    "cursor_cli" => { "accessToken" => "a", "refreshToken" => "r" },
    "claude_code" => { "claudeAiOauth" => { "accessToken" => "a", "refreshToken" => "r", "expiresAt" => 1, "scopes" => [ "user:inference" ] } }
  }.each do |agent_type, credentials|
    test "#{agent_type}: every directory the credential's files create under the agent's home is the agent's" do
      start_host_session(agent_type: agent_type)
      @host_fake.machine.on_exec do |cmd|
        path = cmd.last.to_s[/stat -c '[^']*' (\S+) 2>&1/, 1].to_s.delete("\\")
        [ "#{@host_fake.machine.container.files[path].to_s.bytesize}|644|agent|agent\n", "", 0 ]
      end

      AgentCredentialsService.for(agent_type, runtime: @runtime).write_to_container(@host_handle, credentials, {})

      operations = @host_fake.operations
      assert_equal "host.start", operations.first[:op]
      assert_equal "write_file", operations.second[:op], "the files are written after host.start"
      home = operations.first[:payload].fetch("home")
      owners = replay_directory_owners(operations, home)
      assert_not_empty owners
      assert_equal({}, owners.reject { |_dir, owner| owner == Agents::BaseAdapter.new.container_uid },
                   "directories of #{home} that are not the agent's, with their owner uid")
    end
  end

  test "a host runner's callback proxy is on the machine's loopback, in the session's own port" do
    host = start_host_session

    assert_equal "http://127.0.0.1:#{Runners::Infrastructure::Gateway::Proxy.host_port(host)}/mcp", @runtime.callback_url(:mcp, host)
  end

  test "a runner that is not in host mode still starts with container.start" do
    @runtime.create_container(spec)

    assert_equal "container.start", @host_runner.ops.sole
  end

  test "the runner's image override is the image started" do
    @runner.update!(config: @runner.config.deep_merge("container" => { "image_override" => "registry.internal/agents/claude:7" }))

    @runtime.create_container(spec)

    assert_equal [ "registry.internal/agents/claude:7" ], @host_runner.operations.map { |op| op[:payload]["image"] }
  end

  test "{agent} in the override is the image name of the session's runtime" do
    @runner.update!(config: @runner.config.deep_merge("container" => { "image_override" => "ghcr.io/aixlehq/flow-{agent}:develop" }))
    @session.update!(agent_type: "codex")

    @runtime.create_container(spec)

    assert_equal [ "ghcr.io/aixlehq/flow-codex:develop" ], @host_runner.operations.map { |op| op[:payload]["image"] }
  end

  test "without an override a runner session gets the public image, tagged latest" do
    @runtime.create_container(spec(image: "aixle/claude-code:sha-b258cc1")) # the strategy's hosted image is not used

    assert_equal [ "ghcr.io/aixlehq/flow-claude-code:latest" ], @host_runner.operations.map { |op| op[:payload]["image"] }
  end

  test "a runner session takes its own tag, not the hosted one" do
    Settings.agents.stubs(:image_tag).returns("sha-b258cc1")
    Settings.runners.stubs(:agent_image_tag).returns("1.2.3")

    @runtime.create_container(spec)

    assert_equal [ "ghcr.io/aixlehq/flow-claude-code:1.2.3" ], @host_runner.operations.map { |op| op[:payload]["image"] }
  end

  test "a runner session takes the runner image prefix" do
    Settings.runners.stubs(:agent_image_prefix).returns("registry.example/agents/")
    @session.update!(agent_type: "codex")

    @runtime.create_container(spec)

    assert_equal [ "registry.example/agents/codex:latest" ], @host_runner.operations.map { |op| op[:payload]["image"] }
  end

  test "a runner session takes the per-runtime runner override" do
    Settings.runners.stubs(:agent_images).returns({ "claude_code" => "registry.example/claude@sha256:abc" })

    @runtime.create_container(spec)

    assert_equal [ "registry.example/claude@sha256:abc" ], @host_runner.operations.map { |op| op[:payload]["image"] }
  end

  test "the runner's image override wins over the runner defaults" do
    Settings.runners.stubs(:agent_images).returns({ "claude_code" => "registry.example/claude@sha256:abc" })
    @runner.update!(config: @runner.config.deep_merge("container" => { "image_override" => "registry.internal/agents/claude:7" }))

    @runtime.create_container(spec)

    assert_equal [ "registry.internal/agents/claude:7" ], @host_runner.operations.map { |op| op[:payload]["image"] }
  end

  test "create_container takes a free machine and starts the container with the strategy's env and the runner's options" do
    spec = spec(env_vars: [ "SESSION_ID=#{@session.id}", "TTYD_CMD=bash", "A=b=c" ],
                host_config: { "Memory" => 4.gigabytes, "CpuPeriod" => 100_000, "CpuQuota" => 200_000, "PidsLimit" => 4096 })

    handle = @runtime.create_container(spec)

    assert_equal @environment.id, @session.reload.runner_environment_id
    assert_equal @session.id, @environment.reload.current_session_id
    start = @host_runner.operations.sole
    assert_equal "aixle-#{@environment.key}-#{@session.id}", handle
    assert_equal "container.start", start[:op]
    assert_equal @session.id, start[:session_id]
    assert_equal({
      "image" => IMAGE,
      "env" => { "SESSION_ID" => @session.id.to_s, "TTYD_CMD" => "bash", "A" => "b=c" },
      "workspace_volume" => false,
      "mounts" => [ { "type" => "cache", "name" => "pip", "target" => "/home/agent/.cache/pip" } ],
      "network" => "host", "pid" => "private",
      "resources" => { "cpus" => 2, "memory_bytes" => 8.gigabytes, "pids_limit" => 4096 },
      "privilege_escalation" => false,
      "proxy_port" => 20_000 + (@session.id % 10_000),
      "tunnel" => { "ports" => Runners::Infrastructure::Relay::Tunnel.ports(@session) }
    }, start[:payload])
    assert_not start[:payload].key?("session_id"), "the session is in the envelope, not the payload"
    assert_equal [ IMAGE ], @host_runner.machine.images, "container.start pulled the image"
    ContainerRuntime::FakeHostRunner.identify!(@session, handle)
    assert_equal handle, @runtime.start_container(handle)
    assert @runtime.wait_for_ready(handle)
  end

  test "a create's spec without the session label is refused before anything is sent" do
    assert_raises(ArgumentError) { @runtime.create_container(image: IMAGE, env_vars: [], host_config: {}, labels: {}) }
    assert_empty @host_runner.operations
  end

  test "every runtime call is one op, and each session op names the session" do
    handle = start_session
    @host_runner.machine.on_exec { [ "out\n", "", 0 ] }
    @host_runner.operations.clear

    @runtime.exec(handle, [ "true" ])
    @runtime.exec!(handle, [ "true" ], timeout: 30)
    @runtime.write_file(handle, "/tmp/x", "y", mode: 0o600, uid: 1000, gid: 1000)
    @runtime.read_file(handle, "/tmp/x")
    @runtime.container_status(handle)
    @runtime.container_logs(handle)

    assert_equal %w[exec exec write_file read_file status logs], @host_runner.ops
    assert_equal [ @session.id ] * 6, @host_runner.operations.pluck(:session_id)
    assert_equal({ "cmd" => [ "true" ], "timeout" => 30 }, @host_runner.operations.second[:payload].except("uploads"))
    assert_equal({ "path" => "/tmp/x", "content" => Base64.strict_encode64("y"), "mode" => 0o600, "uid" => 1000, "gid" => 1000 },
                 @host_runner.operations.third[:payload])
    assert_equal "y", @runtime.read_file(handle, "/tmp/x")
    assert RunnerOperation.where(op: "exec").all? { |op| op.deadline_at <= (61 + Runners::Infrastructure::Gateway::ResultUploads.budget).seconds.from_now }
    assert RunnerOperation.where.not(state: %w[pending delivered]).all? { |op| op.encrypted_payload.nil? }
  end

  test "one runtime serves any session: each call finds its session from the admission of its id" do
    other_environment = create(:runner_environment, runner: @runner, key: "aixle-r9-4e5f6a7b")
    other_runner = ContainerRuntime::FakeHostRunner.new(other_environment)
    first = start_session
    other = create(:runner_session, environment: other_environment, runner_environment: nil)
    second = @runtime.create_container(spec(session: other))
    ContainerRuntime::FakeHostRunner.identify!(other, second)

    assert_equal :running, @runtime.container_status(first)
    assert_equal :running, @runtime.container_status(second)
    assert_equal [ @session.id ] * 2, @host_runner.operations.pluck(:session_id)
    assert_equal [ other.id ] * 2, other_runner.operations.pluck(:session_id)
    assert_equal "aixle-#{other_environment.key}-#{other.id}", second
  ensure
    other_runner&.stop
  end

  test "an id that no runner admission has answers as a container that is not there, and sends nothing" do
    start_session
    @host_runner.operations.clear

    assert_equal :missing, @runtime.container_status("aixle-#{@environment.key}-999999")
    assert_raises(ContainerRuntime::ContainerUnreachableError) { @runtime.exec!(nil, [ "true" ]) }
    assert @runtime.session_absent?("not-an-admission")
    assert_empty @host_runner.operations
  end

  test "an op that fails answers as the hosted runtime does" do
    handle = start_session
    @host_runner.answer_with("exec", "status" => "expired")
    @host_runner.answer_with("read_file", "status" => "error", "error" => { "class" => "file_not_found", "message" => "no" })
    @host_runner.answer_with("status", "status" => "error", "error" => { "class" => "session_mismatch", "message" => "not yours" })

    assert_equal 1, @runtime.exec(handle, [ "true" ]).last
    assert_raises(ContainerRuntime::ContainerUnreachableError) { @runtime.exec!(handle, [ "true" ]) }
    assert_nil @runtime.read_file(handle, "/tmp/missing")
    assert_equal :missing, @runtime.container_status(handle)
  end

  test "a session with no machine yet has no container" do
    assert_equal :missing, @runtime.container_status(@identity)
    assert_raises(ContainerRuntime::ContainerUnreachableError) { @runtime.exec!(@identity, [ "true" ]) }
    assert @runtime.session_absent?(@identity)
    assert_empty @host_runner.operations
  end

  test "under reuse, cleanup stops the container, scrubs the machine with the session's image and frees it" do
    handle = start_session
    assert_not @runtime.session_absent?(handle), "a held machine still needs its scrub"

    @runtime.cleanup_session(handle)

    assert_equal %w[container.stop env.scrub], @host_runner.ops.last(2)
    assert_equal [ @session.id, nil ], @host_runner.operations.last(2).pluck(:session_id)
    assert_equal({ "image" => IMAGE }, @host_runner.operations.last[:payload].slice("image"))
    assert_nil @environment.reload.current_session_id
    assert @runtime.session_absent?(handle)
  end

  test "under reset, cleanup stops the container, resets the machine and frees it" do
    @runner.update!(reuse_policy: :reset)
    handle = start_session

    @runtime.cleanup_session(handle)

    assert_equal %w[container.stop env.reset], @host_runner.ops.last(2)
    assert_nil @environment.reload.current_session_id
    assert_equal "registered", @environment.state
  end

  test "a failed session is followed by a reset even under reuse, and the machine stays in rotation" do
    handle = start_session

    @runtime.cleanup_session(handle, failed: true)

    assert_equal %w[container.stop env.reset], @host_runner.ops.last(2)
    @environment.reload
    assert_nil @environment.current_session_id
    assert_equal "registered", @environment.state
  end

  test "a failed scrub is followed by a reset, and the machine is freed when it succeeds" do
    handle = start_session
    @host_runner.answer_with("env.scrub", "status" => "error",
                                          "error" => { "class" => "scrub_failed", "message" => "emptying outputs failed" })

    @runtime.cleanup_session(handle)

    assert_equal %w[container.stop env.scrub env.reset], @host_runner.ops.last(3)
    @environment.reload
    assert_equal "registered", @environment.state
    assert_nil @environment.current_session_id
  end

  test "a failed scrub and a failed reset make the machine failed" do
    handle = start_session
    @host_runner.answer_with("env.scrub", "status" => "error", "error" => { "class" => "scrub_failed", "message" => "no" })
    @host_runner.answer_with("env.reset", "status" => "error", "error" => { "class" => "reset_failed", "message" => "volume in use" })

    @runtime.cleanup_session(handle)

    @environment.reload
    assert_equal "failed", @environment.state
    assert_match(/failed to reset after session #{@session.id}: reset_failed: volume in use/, @environment.state_reason)
  end

  test "any number of failed sessions in a row leave the machine in rotation once its reset succeeds" do
    handle = start_session
    @runtime.cleanup_session(handle, failed: true)

    3.times do
      session = another_session
      Runners::Core::Allocation.acquire!(session)
      identity = ContainerRuntime::FakeHostRunner.identify!(session).runtime_id
      @runtime.cleanup_session(identity, failed: true)
    end

    @environment.reload
    assert_equal [ "registered", nil, nil ], [ @environment.state, @environment.current_session_id, @environment.state_reason ]
    assert_equal @environment, Runners::Core::Allocation.acquire!(another_session)
  end

  test "the cleanup identity finds the session as its container's name does" do
    start_session(identify: false)

    assert_not @runtime.session_absent?(@identity)
    @runtime.cleanup_session(@identity)

    assert_equal %w[container.stop env.scrub], @host_runner.ops.last(2)
    assert_nil @environment.reload.current_session_id
  end

  test "a failed reset moves the machine to failed, with the reason, and the session's cleanup is over" do
    @runner.update!(reuse_policy: :reset)
    handle = start_session
    @host_runner.answer_with("env.reset", "status" => "error",
                                          "error" => { "class" => "reset_failed", "message" => "volume aixle-ws-x is in use" })

    @runtime.cleanup_session(handle)

    @environment.reload
    assert_equal "failed", @environment.state
    assert_nil @environment.current_session_id, "the session no longer holds it"
    assert_equal "#{@environment.display_name} failed to reset after session #{@session.id}: reset_failed: volume aixle-ws-x is in use",
                 @environment.state_reason
    assert @runtime.session_absent?(handle)
    assert_raises(Runners::Errors::NoEnvironment) { Runners::Core::Allocation.acquire!(another_session) }
  end

  test "a failed container.stop is logged and the scrub still runs" do
    handle = start_session
    @host_runner.answer_with("container.stop", "status" => "error",
                                               "error" => { "class" => "docker_error", "message" => "the daemon refused" })

    @runtime.cleanup_session(handle)

    assert_equal %w[container.stop env.scrub], @host_runner.ops.last(2)
    assert_nil @environment.reload.current_session_id
    assert_equal "registered", @environment.state
  end

  test "a session that holds no machine sends nothing: its ops answer as a container that is not there" do
    handle = start_session
    @runtime.cleanup_session(handle)
    @host_runner.operations.clear

    assert_raises(ContainerRuntime::ContainerUnreachableError) { @runtime.exec!(handle, [ "true" ]) }
    assert_equal 1, @runtime.exec(handle, [ "true" ]).last
    assert_equal :missing, @runtime.container_status(handle)
    assert_nil @runtime.read_file(handle, "/tmp/x")
    assert_not @runtime.write_file(handle, "/tmp/x", "y")
    assert_nothing_raised { @runtime.stop_container(handle) }
    @runtime.cleanup_session(handle)

    assert_empty @host_runner.operations, "a late op of a finished session never reaches the machine"
  end

  test "a pull that fails in container.start fails the create with the runner's words, and the machine waits for the cleanup" do
    @host_runner.answer_with("container.start", "status" => "error",
                                                "error" => { "class" => "image_pull_failed", "message" => "pull access denied" })

    @runner.update!(config: @runner.config.deep_merge("container" => { "image_override" => "ghcr.io/aixlehq/nope:1" }))

    error = assert_raises(ContainerRuntime::CreateRefusedError) { @runtime.create_container(spec) }

    assert_match(%r{Could not pull ghcr.io/aixlehq/nope:1: container.start failed: image_pull_failed: pull access denied}, error.message)
    assert_equal @session.id, @environment.reload.current_session_id, "the cleanup frees the machine (AdmittedPhaseActivity)"
    assert_not @runtime.session_absent?(@identity)
  end

  test "every refusal the runner answers is a refused create; an expired create is not" do
    %w[container_start_failed volume_not_owned forbidden_mount invalid_payload].each do |klass|
      @host_runner.answer_with("container.start", "status" => "error", "error" => { "class" => klass, "message" => "no" })

      error = assert_raises(ContainerRuntime::CreateRefusedError, klass) { @runtime.create_container(spec) }
      assert_match(/container.start failed: #{klass}: no/, error.message)
    end
    @host_runner.answer_with("container.start", "status" => "expired")

    error = assert_raises(RuntimeError) { @runtime.create_container(spec) }
    assert_not_kind_of ContainerRuntime::CreateRefusedError, error, "nobody knows what an expired create left"
  end

  # The holder was read before the pause; the machine changed hands during it.
  test "a session op and an env.reset of a session that released its machine after the read are not created" do
    handle = start_session
    observed = RunnerEnvironment.held_by(@session)
    Runners::Infrastructure::Store::Environments.free!(observed, @session)
    next_session = another_session
    Runners::Core::Allocation.acquire!(next_session)
    RunnerEnvironment.stubs(:held_by).with(@session).returns(observed)
    RunnerEnvironment.stubs(:held_by).with(next_session).returns(@environment.reload)
    @host_runner.operations.clear

    assert_raises(ContainerRuntime::ContainerUnreachableError) { @runtime.exec!(handle, [ "true" ]) }
    @runtime.cleanup_session(handle)

    assert_empty @host_runner.operations, "neither op reached the next session's machine"
    @environment.reload
    assert_equal [ "registered", next_session.id ], [ @environment.state, @environment.current_session_id ],
                 "the late reset's failure leaves the next session's hold alone"
  end

  test "the cleanup is not ready while an op of the session is unfinished on its machine" do
    handle = start_session
    assert @runtime.cleanup_ready?(handle)
    @host_runner.answer_with("logs", :none)
    operation = Runners::Infrastructure::Operations::Queue.enqueue!(@environment, op: "logs", payload: {}, deadline_at: 1.minute.from_now,
                                                           session: @session)

    assert_not @runtime.cleanup_ready?(handle)
    Runners::Infrastructure::Operations::Queue.record_result!(operation, status: "ok", data: { "tail" => "" })
    assert @runtime.cleanup_ready?(handle)
    assert @runtime.cleanup_ready?("not-an-admission"), "a session without a machine has nothing queued"
  end

  # The session holds the machine, so every op on it is the session's, an
  # env.reset, which names no session on the wire, included.
  test "a cleanup retry behind an unfinished env.reset queues nothing until that reset finishes or expires" do
    handle = start_session
    @host_runner.answer_with("env.reset", :none)
    pending_reset = Runners::Infrastructure::Operations::Queue.enqueue!(@environment, op: "env.reset", payload: {}, deadline_at: 1.minute.from_now,
                                                               session: @session)
    assert_equal @session.id, pending_reset.terminal_session_id
    @host_runner.operations.clear

    assert_not @runtime.cleanup_ready?(handle), "the retry would queue container.stop and env.reset behind the reset"
    Runners::Infrastructure::Operations::Queue.expire!(pending_reset)
    assert @runtime.cleanup_ready?(handle), "an expired reset holds the cleanup up no longer"

    finished_reset = Runners::Infrastructure::Operations::Queue.enqueue!(@environment, op: "env.reset", payload: {}, deadline_at: 1.minute.from_now,
                                                                session: @session)
    assert_not @runtime.cleanup_ready?(handle)
    Runners::Infrastructure::Operations::Queue.record_result!(finished_reset, status: "ok", data: { "removed_containers" => [] })
    assert @runtime.cleanup_ready?(handle), "a finished reset holds the cleanup up no longer"
    assert_equal %w[env.reset], @host_runner.ops, "nothing but the test's own reset was queued"
  end

  # The admission's runtime_id is what create_container returns, and every
  # later call resolves its session from it: the runner's answer must not
  # choose it.
  test "a container.start answer that names another session's container is an error, and no later call reaches that session" do
    # Another runner, so that the other session cannot take this session's machine.
    other_environment = create(:runner_environment, runner: create(:runner, :manual), key: "aixle-r9-4e5f6a7b")
    other_runner = ContainerRuntime::FakeHostRunner.new(other_environment)
    other = create(:runner_session, environment: other_environment, runner_environment: nil)
    others_container = @runtime.create_container(spec(session: other))
    assert_equal other.id, other_environment.reload.current_session_id
    ContainerRuntime::FakeHostRunner.identify!(other, others_container)
    other_runner.operations.clear
    @host_runner.answer_with("container.start") do |_payload, session_id|
      @host_runner.machine.start(session_id)
      { "status" => "ok", "data" => { "container_id" => "f" * 64, "name" => others_container } }
    end

    error = assert_raises(RuntimeError) { @runtime.create_container(spec) }

    assert_not_kind_of ContainerRuntime::CreateRefusedError, error, "the runner may have created a container"
    assert_match(/answered the container "#{others_container}", not the session's "aixle-#{@environment.key}-#{@session.id}"/,
                 error.message)
    # The admission keeps the cleanup identity, as AdmittedPhaseActivity leaves it after a failed create.
    @runtime.container_status(@identity)
    @runtime.cleanup_session(@identity)
    assert_empty other_runner.operations, "no call of the session reached the other session's machine"
    assert_equal %w[container.start status container.stop env.scrub], @host_runner.ops
    assert_equal other.id, other_environment.reload.current_session_id
    assert_equal :running, @runtime.container_status(others_container)
  ensure
    other_runner&.stop
  end

  test "a capped runtime, as the scanners use, gives every op that cap at most" do
    handle = start_session
    capped = ContainerRuntime.for_session(@session, op_timeout: 15)

    capped.container_status(handle)

    assert_operator RunnerOperation.order(:id).last.deadline_at, :<=, 16.seconds.from_now
  end

  test "a scan-capped exec keeps its cap with upload slots offered: the cap applies after the upload budget" do
    handle = start_session
    @host_runner.operations.clear
    capped = ContainerRuntime.for_session(@session, op_timeout: Settings.runners.scan_op_timeout)

    capped.exec(handle, [ "true" ])

    op = RunnerOperation.where(op: "exec").order(:id).last
    assert @host_runner.operations.last[:payload].key?("uploads"), "the exec offers upload slots"
    assert_in_delta Settings.runners.scan_op_timeout, op.deadline_at - op.created_at, 2
  end

  test "an op's deadline is the end of the activity that sends it, less the margin" do
    handle = start_session
    finished = in_activity(20.0, DeadlineProbe, handle)

    assert_operator finished, :<=, (21 - ContainerRuntime::RunnerRuntime::ACTIVITY_MARGIN).seconds.from_now
    assert_operator finished, :>=, (14 - ContainerRuntime::RunnerRuntime::ACTIVITY_MARGIN).seconds.from_now
  end

  # == output and files over the 1 MiB output cap (PROTOCOL.md §6.5) ==

  test "an exec and a read_file carry a signed upload slot for each output, valid past the op's deadline" do
    handle = start_session
    @host_runner.operations.clear

    @runtime.exec(handle, [ "true" ], timeout: 30)
    @runtime.read_file(handle, "/tmp/x")
    @runtime.write_file(handle, "/tmp/x", "y")

    exec, read, write = @host_runner.operations.pluck(:payload)
    assert_equal %w[stdout stderr], exec["uploads"].keys
    assert_equal %w[content], read["uploads"].keys
    assert_not write.key?("uploads"), "only the ops that return output carry slots"
    slot = exec["uploads"]["stdout"]
    assert_equal %w[id max_bytes url], slot.keys.sort
    assert_equal Settings.runners.upload_limit, slot["max_bytes"]
    assert_match(/\A\h{60}\z/, slot["id"])
    assert_includes slot["url"], "cache/#{slot['id']}", "the URL addresses the slot's own object"
    assert_equal 3, [ exec["uploads"].values, read["uploads"].values ].flatten.pluck("id").uniq.size, "every slot is its own object"
  end

  test "a file over the output cap comes back whole through the upload, and the object is removed" do
    handle = start_session
    big = "log line\n".b * (ContainerRuntime::FakeHostRunner::OUTPUT_CAP / 4)
    @host_runner.machine.container.files["/tmp/terminal_output.log"] = big

    content = @runtime.read_file(handle, "/tmp/terminal_output.log")

    assert_equal big, content
    assert_operator content.bytesize, :>, ContainerRuntime::FakeHostRunner::OUTPUT_CAP
    assert_equal Encoding::BINARY, content.encoding
    id = @host_runner.operations.last[:payload].dig("uploads", "content", "id")
    assert_not Shrine.storages[:cache].exists?(id), "the object is removed once it is read"
    assert RunnerOperation.where(op: "read_file").all? { |op| op.encrypted_payload.nil? }, "the signed URLs leave the payload with the result"
  end

  test "exec output over the output cap comes back whole through the upload" do
    handle = start_session
    cap = ContainerRuntime::FakeHostRunner::OUTPUT_CAP
    # Bytes that are not UTF-8 arrive as U+FFFD, as they do inline.
    out = ("é".b * cap) + "\xFF\n".b + "last line\n".b
    @host_runner.machine.on_exec { [ out, "warn\n", 3 ] }

    stdout, stderr, code = @runtime.exec(handle, [ "cat", "/tmp/big" ])

    assert_equal 3, code
    assert_equal [ "warn\n" ], stderr
    assert_equal "last line\n", stdout.last
    expected = ("é" * cap) + "\uFFFD\n"
    assert_equal expected, stdout.first
    assert_equal Encoding::UTF_8, stdout.first.encoding
    assert stdout.all?(&:valid_encoding?)
    assert_equal 2, stdout.size
  end

  test "an op that carries slots gets a budget that fits an upload of the largest size, and one without them does not" do
    handle = start_session
    @host_runner.operations.clear
    budget = Runners::Infrastructure::Gateway::ResultUploads.budget
    assert_equal 62, budget, "32 MiB at 1 MiB/s, and 30 s for the last request and the result"

    @runtime.exec(handle, [ "true" ], timeout: 30)
    @runtime.write_file(handle, "/tmp/x", "y")

    with_slots, without = RunnerOperation.where(op: %w[exec write_file]).order(:id).to_a
    own_time = 30 + ContainerRuntime::RunnerRuntime::EXEC_GRACE
    assert_in_delta own_time + budget, with_slots.deadline_at - with_slots.created_at, 2
    assert_in_delta Settings.runners.op_timeout, without.deadline_at - without.created_at, 2
  end

  test "an upload that cannot finish before the deadline falls back to the first MiB, which the exec marks truncated" do
    handle = start_session
    cap = ContainerRuntime::FakeHostRunner::OUTPUT_CAP
    @host_runner.answer_with("exec") do |_payload, _session|
      { "status" => "ok", "exit_code" => 0, "stdout" => "x" * cap, "stderr" => "",
        "data" => { "stdout_truncated" => true, "stderr_truncated" => false,
                    "upload_errors" => { "stdout" => "uploading the stdout failed: the op's deadline has passed" } } }
    end

    log = StringIO.new
    previous = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log)
    begin
      stdout, _stderr, code = @runtime.exec(handle, [ "cat", "/tmp/big" ])
    ensure
      Rails.logger = previous
    end

    assert_equal 0, code
    assert_equal cap, stdout.join.bytesize
    assert_match(/stdout of `\/tmp\/big` was not collected whole.*cut to the first 1 MiB/, log.string)
  end

  test "where the storage cannot sign, no slot is issued, no time is added, and the cut output is reported with the reason" do
    restore_cache_storage
    handle = start_session
    @host_runner.operations.clear
    big = "x".b * (ContainerRuntime::FakeHostRunner::OUTPUT_CAP + 1)
    @host_runner.machine.container.files["/tmp/big"] = big

    assert_nil @runtime.read_file(handle, "/tmp/big")

    op = RunnerOperation.where(op: "read_file").order(:id).last
    assert_not @host_runner.operations.last[:payload].key?("uploads")
    assert_in_delta Settings.runners.op_timeout, op.deadline_at - op.created_at, 2
    result = @runtime.read_file_result(handle, "/tmp/big")
    assert_nil result.content
    assert_not result.whole?
    assert_match(/S3-compatible storage/, result.reason)
    assert_not_respond_to @runtime, :take_uncollected_whole, "the runtime keeps no notes of a session"
  end

  test "read_file_result says why a file that is too large did not come back, with a storage that presigns" do
    handle = start_session
    @host_runner.answer_with("read_file", "status" => "error",
                                          "error" => { "class" => "file_too_large", "message" => "uploading it failed: 403" })

    result = @runtime.read_file_result(handle, "/tmp/big")

    assert_nil result.content
    assert_not result.whole?
    assert_match(/file_too_large.*uploading it failed: 403/, result.reason)
    assert_no_match(/S3-compatible/, result.reason)
  end

  test "read_file_result answers a file read whole, and one that is just missing, as whole" do
    handle = start_session
    @host_runner.machine.container.files["/tmp/x"] = "y"

    whole = @runtime.read_file_result(handle, "/tmp/x")
    assert_equal "y", whole.content
    assert whole.whole?
    assert_nil whole.reason

    @host_runner.answer_with("read_file", "status" => "error", "error" => { "class" => "file_not_found", "message" => "no" })
    missing = @runtime.read_file_result(handle, "/tmp/missing")
    assert_nil missing.content
    assert missing.whole?, "a file that is not there was not cut"
  end

  test "a stream under the cap stays inline, and nothing is fetched or removed" do
    handle = start_session
    @host_runner.machine.on_exec { [ "out\n", "", 0 ] }
    Runners::Infrastructure::Gateway::ResultUploads.expects(:claim).never
    Runners::Infrastructure::Gateway::ResultUploads.expects(:discard).never

    assert_equal [ [ "out\n" ], [], 0 ], @runtime.exec(handle, [ "true" ])
  end

  test "a file the runner could not send is nil, as an unreadable file is on hosted" do
    handle = start_session
    @host_runner.answer_with("read_file", "status" => "error",
                                          "error" => { "class" => "file_too_large", "message" => "uploading it failed: 403" })

    assert_nil @runtime.read_file(handle, "/tmp/big")
  end

  test "an upload the result names is claimed only as the slot the platform issued for it" do
    handle = start_session
    @host_runner.answer_with("read_file") do |_payload, _session|
      Shrine.storages[:cache].upload(StringIO.new("other bytes"), "f" * 60)
      { "status" => "ok", "data" => { "size" => 11, "uploads" => { "content" => { "id" => "f" * 60, "size" => 11 } } } }
    end

    assert_nil @runtime.read_file(handle, "/tmp/big"), "an object that is not the slot's own is never read"
    assert Shrine.storages[:cache].exists?("f" * 60), "and never removed"
  end

  test "an upload that is missing, over the limit or of another size is no output, and the exec says so in stderr" do
    handle = start_session
    { "missing" => nil, "mismatch" => "x" * 10, "over the limit" => "x" * 40 }.each do |name, bytes|
      Runners::Infrastructure::Gateway::ResultUploads.stubs(:limit).returns(20)
      claimed_size = name == "mismatch" ? 11 : (bytes&.bytesize || 5)
      @host_runner.answer_with("exec") do |payload, _session|
        slot = payload.dig("uploads", "stdout")
        Shrine.storages[:cache].upload(StringIO.new(bytes), slot["id"]) if bytes
        { "status" => "ok", "exit_code" => 0, "stderr" => "",
          "data" => { "uploads" => { "stdout" => { "id" => slot["id"], "size" => claimed_size } } } }
      end

      stdout, stderr, code = @runtime.exec(handle, [ "cat", "/big" ])

      assert_equal 0, code, name
      assert_empty stdout, name
      assert_match(/upload for stdout/, stderr.join, name)
    end
  end

  test "an op that expired removes the objects of its slots, since the runner may have uploaded before its result was lost" do
    handle = start_session
    uploaded = nil
    @host_runner.answer_with("read_file") do |payload, _session|
      uploaded = payload.dig("uploads", "content", "id")
      Shrine.storages[:cache].upload(StringIO.new("late"), uploaded)
      { "status" => "expired" }
    end

    assert_nil @runtime.read_file(handle, "/tmp/big")

    assert_not_nil uploaded
    assert_not Shrine.storages[:cache].exists?(uploaded)
  end

  test "a storage that cannot be read fails the one output, not the call" do
    handle = start_session
    big = "x".b * (ContainerRuntime::FakeHostRunner::OUTPUT_CAP + 1)
    @host_runner.machine.container.files["/tmp/big"] = big
    Runners::Infrastructure::Gateway::ResultUploads.stubs(:claim).raises(Errno::ECONNRESET)

    assert_nil @runtime.read_file(handle, "/tmp/big")
  end

  # The wait for an op ends at its deadline, inside the activity, so an
  # unanswered reset reaches the machine's failure before the activity ends.
  test "cleanup inside an activity with an unanswered env.reset ends with the machine failed and the reason" do
    @runner.update!(reuse_policy: :reset)
    handle = start_session
    @host_runner.answer_with("env.reset", :none)

    in_activity(ContainerRuntime::RunnerRuntime::ACTIVITY_MARGIN + 1.0, CleanupProbe, handle)

    @environment.reload
    assert_equal "failed", @environment.state
    assert_nil @environment.current_session_id
    assert_equal "#{@environment.display_name} failed to reset after session #{@session.id}: the runner did not answer",
                 @environment.state_reason
    assert RunnerOperation.find_by(op: "env.reset").expired?
  end

  # DESIGN.md §6.7: after an outage longer than the grace the machine is reset
  # when it is heard again. A machine heard just long enough to be sent the reset,
  # and not heard when that reset expires, is not failed.
  test "an unanswered env.reset of a session that lost contact keeps the machine while it is not heard, and it is reset when heard again" do
    @runner.update!(reuse_policy: :reset)
    handle = start_session
    @session.mark_contact_lost!(Time.current)
    @environment.update_columns(last_heartbeat_at: Time.current)
    @host_runner.answer_with("env.reset") do
      @environment.update_columns(last_heartbeat_at: 10.minutes.ago)
      :none
    end

    in_activity(ContainerRuntime::RunnerRuntime::ACTIVITY_MARGIN + 1.0, CleanupProbe, handle)

    @environment.reload
    assert_equal "registered", @environment.state
    assert_equal @session.id, @environment.current_session_id, "the session keeps the machine"
    assert RunnerOperation.find_by(op: "env.reset").expired?
    assert_not @runtime.session_absent?(handle)

    @environment.update_columns(last_heartbeat_at: 10.minutes.ago)
    assert_not @runtime.cleanup_ready?(handle), "nothing is sent while the machine is away"

    @environment.update_columns(last_heartbeat_at: Time.current)
    @host_runner.answer_with("env.reset", nil)
    assert @runtime.cleanup_ready?(handle)
    @runtime.cleanup_session(handle, failed: true)

    @environment.reload
    assert_nil @environment.current_session_id
    assert_equal "registered", @environment.state
    assert_equal "idle", @environment.display_state
  end

  # A runner that heartbeats but never runs ops would otherwise be reset every
  # op timeout without end, holding its slot unseen.
  test "an unanswered env.reset of a session that lost contact fails the machine when it was heard throughout" do
    @runner.update!(reuse_policy: :reset)
    handle = start_session
    @session.mark_contact_lost!(Time.current)
    @environment.update_columns(last_heartbeat_at: Time.current)
    @host_runner.answer_with("env.reset", :none)

    in_activity(ContainerRuntime::RunnerRuntime::ACTIVITY_MARGIN + 1.0, CleanupProbe, handle)

    @environment.reload
    assert_equal "failed", @environment.state
    assert_nil @environment.current_session_id
    assert_equal "#{@environment.display_name} failed to reset after session #{@session.id}: the runner did not answer",
                 @environment.state_reason
  end

  # As ToolStrategy#wait_with_heartbeat: a stopped session stops waiting at once.
  # CancelProbe does not take Temporal's asynchronous raise, so it is the
  # wait's own check that stops it.
  test "the wait for an op checks the activity's cancellation on every look" do
    handle = start_session
    cancellation, cancel = Temporalio::Cancellation.new
    # The session is stopped once the op is on the queue, and the runner never answers.
    @host_runner.answer_with("status") do
      cancel.call
      :none
    end
    started = Time.current

    assert_raises(Temporalio::Error::CanceledError) do
      in_activity(60.0, CancelProbe, handle, cancellation: cancellation)
    end
    assert_operator Time.current - started, :<, 5, "the wait did not stop at the cancellation"
    assert RunnerOperation.find_by(op: "status").deliverable?, "the op is left to its deadline"
  end

  # Sends one op from inside an activity and reports its deadline.
  class DeadlineProbe < Temporalio::Activity::Definition
    def execute(runtime, id)
      runtime.container_status(id)
      RunnerOperation.order(:id).last.deadline_at
    end
  end

  class CancelProbe < Temporalio::Activity::Definition
    activity_cancel_raise false

    def execute(runtime, id)
      runtime.container_status(id)
    end
  end

  class CleanupProbe < Temporalio::Activity::Definition
    def execute(runtime, id)
      runtime.cleanup_session(id)
      nil
    end
  end

  private

  def host_runner = @host_fake

  # The owner of each directory the ops' write_file calls create under `home`, by the runner's
  # rule: the file's owner when it is not root's, root otherwise.
  def replay_directory_owners(operations, home)
    owners = {}
    operations.select { |op| op[:op] == "write_file" }.each do |op|
      uid = op[:payload]["uid"].to_i
      missing = []
      dir = File.dirname(op[:payload]["path"])
      until dir == "/" || owners.key?(dir) || dir == home
        missing.unshift(dir)
        dir = File.dirname(dir)
      end
      missing.each { |d| owners[d] = uid if d.start_with?("#{home}/") }
    end
    owners
  end

  # A session on a host-mode `coder` runner, holding an idle workspace.
  def start_host_session(agent_type: "claude_code")
    runner = create(:runner, :coder, config: { "execution_mode" => "host" })
    environment = create(:runner_environment, runner: runner, state: :idle)
    session = create(:runner_session, :holding, environment: environment, agent_type: agent_type)
    @host_fake = ContainerRuntime::FakeHostRunner.new(environment)
    @host_handle = @runtime.create_container(spec(session: session))
    ContainerRuntime::FakeHostRunner.identify!(session, @host_handle)
    session
  end

  def spec(session: @session, image: IMAGE, env_vars: [], host_config: {})
    { image: image, env_vars: env_vars, host_config: host_config, privilege_escalation: false,
      labels: { "aixle.session_id" => session.id.to_s } }
  end

  # Creates the session's container, and gives its admission the container's
  # name as AdmittedPhaseActivity does once the create returns.
  def start_session(identify: true)
    handle = @runtime.create_container(spec)
    ContainerRuntime::FakeHostRunner.identify!(@session, handle) if identify
    handle
  end

  def another_session
    create(:runner_session, environment: @environment, runner_environment: nil)
  end

  def in_activity(timeout, activity, id, cancellation: Temporalio::Cancellation.new)
    info = Temporalio::Testing::ActivityEnvironment.default_info.with(started_time: Time.current, start_to_close_timeout: timeout)
    Temporalio::Testing::ActivityEnvironment.new(info: info, cancellation: cancellation,
                                                 activity_executors: TemporalActivityHelper::EXECUTORS)
                                            .run(activity, @runtime, id)
  end
end
