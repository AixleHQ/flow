# frozen_string_literal: true

require "test_helper"

class ContainerStrategies::CustomToolStrategyTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @tool = create(:tool, scope: @project, docker_image: "node:20", command: "node /workspace/main.js")
  end

  teardown do
    cleanup_runtime_overrides
  end

  test "resolve_image returns tool docker_image" do
    strategy = build_strategy
    assert_equal "node:20", strategy.resolve_image
  end

  test "build_working_dir returns /workspace" do
    strategy = build_strategy
    assert_equal "/workspace", strategy.build_working_dir
  end

  test "a placeholder gives the command its argument, bare or inside quotes" do
    @tool.update!(command: %q(printf '%s|' {{message}} "{{message}}" '{{message}}' {{missing}}))

    assert_equal "hello|world|hello world|hello world|{{missing}}|", run_command(parameters: { message: "hello world" })
  end

  test "an argument is data to the shell, whatever it holds" do
    hostile = %q[x"; echo INJECTED; ': $(echo INJECTED) `echo INJECTED` \ end]
    @tool.update!(command: %q(printf '%s|' "{{message}}" '{{message}}'; printf '%s' {{message}} >/dev/null))

    assert_equal "#{hostile}|#{hostile}|", run_command(parameters: { message: hostile })
  end

  # A Kubernetes pod runs its command the moment it exists, before any file can
  # be written into it, so a tool with files waits behind a gate instead.
  test "a quote inside a comment does not change how a placeholder after it is read" do
    @tool.update!(command: "# don't touch\nprintf '%s|' '{{name}}' \"{{name}}\"")

    assert_equal "a b|a b|", run_command(parameters: { name: "a b" })
  end

  test "a here-document or a command substitution takes a plain word as it is" do
    @tool.update!(command: "cat <<'EOF'\n{{name}} it's\nEOF\nprintf '%s' \"$(echo '{{name}}')\"")

    assert_equal "v1.2_x it's\nv1.2_x", run_command(parameters: { name: "v1.2_x" })
  end

  test "a here-document or a command substitution refuses a value the shell would read" do
    @tool.update!(command: "cat <<EOF\n{{name}}\nEOF")
    strategy = build_strategy(parameters: { name: "x; rm -rf /" })

    error = assert_raises(ArgumentError) { strategy.build_cmd }
    assert_match(/Write "\$NAME" in the command instead/, error.message)
  end

  test "two parameters whose names differ only in punctuation or case keep their own values" do
    @tool.update!(command: "printf '%s|' {{my-key}} {{my_key}} {{Path}} {{path}}")

    assert_equal "a|b|c|d|", run_command(parameters: { "my-key" => "a", "my_key" => "b", "Path" => "c", "path" => "d" })
  end

  test "an unknown placeholder inside single quotes is left as written" do
    @tool.update!(command: "printf '%s' '{{missing}}'")

    assert_equal "{{missing}}", run_command(parameters: {})
  end

  test "build_cmd holds a tool with files behind the start gate" do
    @tool.tool_files.create!(path: "/workspace/script.py", content: "print('hi')")

    shell = build_strategy.build_cmd.last

    assert_match(/until \[ -e #{Regexp.escape(ContainerStrategies::CustomToolStrategy::START_GATE)} \]/, shell)
    assert shell.end_with?("exec /bin/sh -c #{Shellwords.escape(@tool.command)}")
  end

  test "start_container writes every tool file before it opens the gate" do
    @tool.tool_files.create!(path: "/workspace/script.py", content: "print('hi')")
    runtime = stub_container_runtime
    strategy = build_strategy

    strategy.start_container(container_id: "ctr-1")

    order = runtime.fs.keys
    assert_equal "print('hi')", runtime.fs["/workspace/script.py"]
    assert_operator order.index("/workspace/script.py"), :<, order.index(ContainerStrategies::CustomToolStrategy::START_GATE)
  end

  test "start_container writes a binary whose bytes match the checksum taken at upload" do
    @tool.tool_files.create!(path: "/workspace/report", file: StringIO.new("\x7FELF v1".b))
    runtime = stub_container_runtime

    build_strategy.start_container(container_id: "ctr-1")

    assert_equal "\x7FELF v1".b, runtime.fs["/workspace/report"].b
  end

  # The serving digest pins the checksum in the row; this catches the bytes
  # behind it changing in storage.
  test "start_container refuses a binary whose stored bytes no longer match its checksum" do
    binary = @tool.tool_files.create!(path: "/workspace/report", file: StringIO.new("\x7FELF v1".b))
    binary.file.storage.upload(StringIO.new("\x7FELF evil".b), binary.file.id)
    runtime = stub_container_runtime

    error = assert_raises(RuntimeError) { build_strategy.start_container(container_id: "ctr-1") }

    assert_match(%r{/workspace/report does not match the checksum}, error.message)
    assert_nil runtime.fs[ContainerStrategies::CustomToolStrategy::START_GATE]
  end

  # The command waits for the gate, so a gate that never appears would hold the
  # tool until its whole timeout instead of failing the call.
  test "start_container fails when it cannot open the gate" do
    @tool.tool_files.create!(path: "/workspace/script.py", content: "print('hi')")
    stub_container_runtime.fail_write(ContainerStrategies::CustomToolStrategy::START_GATE)

    error = assert_raises(ContainerRuntime::WriteFileError) { build_strategy.start_container(container_id: "ctr-1") }
    assert_match(ContainerStrategies::CustomToolStrategy::START_GATE, error.message)
  end

  test "start_container goes on when the gate's answer was lost and the command has already ended" do
    @tool.tool_files.create!(path: "/workspace/script.py", content: "print('hi')")
    runtime = stub_container_runtime.fail_write(ContainerStrategies::CustomToolStrategy::START_GATE,
      reason: "exec connection closed before the exit status (2 attempts)", exit_code: nil)
    runtime.stubs(:container_status).returns(:running, :terminated)
    strategy = build_strategy

    assert_equal({}, strategy.start_container(container_id: "ctr-1"))
  end

  test "start_container goes on when the gate's answer was lost and the command is still running" do
    @tool.tool_files.create!(path: "/workspace/script.py", content: "print('hi')")
    runtime = stub_container_runtime.fail_write(ContainerStrategies::CustomToolStrategy::START_GATE,
      reason: "exec connection closed before the exit status (2 attempts)", exit_code: nil)
    runtime.answer_exec(ContainerStrategies::CustomToolStrategy::START_GATE, stdout: "open\n")
    strategy = build_strategy

    assert_equal({}, strategy.start_container(container_id: "ctr-1"))
  end

  test "start_container fails when the gate's answer was lost and the container is still waiting" do
    @tool.tool_files.create!(path: "/workspace/script.py", content: "print('hi')")
    stub_container_runtime.fail_write(ContainerStrategies::CustomToolStrategy::START_GATE,
      reason: "exec connection closed before the exit status (2 attempts)", exit_code: nil)
    strategy = build_strategy

    error = assert_raises(ContainerRuntime::WriteFileError) { strategy.start_container(container_id: "ctr-1") }
    assert_match("exec connection closed before the exit status (2 attempts)", error.reason)
  end

  test "start_container goes on when the second gate write was killed with the container" do
    @tool.tool_files.create!(path: "/workspace/script.py", content: "print('hi')")
    runtime = stub_container_runtime.fail_write(ContainerStrategies::CustomToolStrategy::START_GATE, exit_code: 137)
    runtime.set_container_status(:terminated)

    assert_equal({}, build_strategy.start_container(container_id: "ctr-1"))
  end

  test "a tool image whose user cannot write the workspace is told how to fix the image" do
    @tool.tool_files.create!(path: "/workspace/script.py", content: "print('hi')")
    runtime = stub_container_runtime.fail_write("/workspace/script.py", reason: "Cannot open: Permission denied")

    error = assert_raises(ContainerStrategies::CustomToolStrategy::ImageNotWritable) do
      build_strategy.start_container(container_id: "ctr-1")
    end

    assert_match(/Permission denied/, error.message)
    assert_match(/chown -R <user> \/workspace/, error.message)
    assert_nil runtime.fs[ContainerStrategies::CustomToolStrategy::START_GATE]
  end

  test "a tool image whose user cannot write one directory of the workspace is told which one" do
    @tool.tool_files.create!(path: "/workspace/lib/helper.py", content: "print('hi')")
    stub_container_runtime.fail_write("/workspace/lib/helper.py", reason: "Cannot open: Permission denied")

    error = assert_raises(ContainerStrategies::CustomToolStrategy::ImageNotWritable) do
      build_strategy.start_container(container_id: "ctr-1")
    end

    assert_includes error.message, "cannot write /workspace/lib:"
    assert_includes error.message, "mkdir -p /workspace/lib && chown -R <user> /workspace"
  end

  test "a workspace file refused for no known reason is not blamed on the image" do
    @tool.tool_files.create!(path: "/workspace/script.py", content: "print('hi')")
    stub_container_runtime.fail_write("/workspace/script.py")

    error = assert_raises(ContainerRuntime::WriteFileError) { build_strategy.start_container(container_id: "ctr-1") }

    assert_instance_of ContainerRuntime::WriteFileError, error
  end

  test "a tool without files runs its command directly" do
    assert_equal [ "/bin/sh", "-c", @tool.command ], build_strategy.build_cmd
  end

  test "build_env_vars includes parameters as uppercase env" do
    strategy = build_strategy(parameters: { channel: "general", range: "7d" })
    env = strategy.build_env_vars
    assert_includes env, "CHANNEL=general"
    assert_includes env, "RANGE=7d"
  end

  test "build_env_vars includes project env" do
    strategy = build_strategy(project: @project)
    env = strategy.build_env_vars
    assert env.any? { |e| e.start_with?("AIXLE_PROJECT_ID=") }
    assert env.any? { |e| e.start_with?("AIXLE_PROJECT_NAME=") }
  end

  test "build_labels contains tool metadata" do
    strategy = build_strategy
    labels = strategy.build_labels
    assert_equal "tool_execution", labels["aixle.type"]
    assert_equal @tool.id.to_s, labels["aixle.tool_id"]
    assert_equal @tool.name, labels["aixle.tool_name"]
  end

  test "build_host_config applies resource limits" do
    strategy = build_strategy
    hc = strategy.build_host_config
    assert hc["Memory"].present?
    assert hc["CpuQuota"].present?
    refute hc["AutoRemove"]
  end

  test "before_create_container raises without docker_image" do
    @tool.update_column(:docker_image, nil)
    strategy = build_strategy
    error = assert_raises(ArgumentError) { strategy.before_create_container }
    assert_match(/docker_image/, error.message)
  end

  # A repository-bound call carries a reference; the token is minted here, in
  # the activity, narrowed to that repository, and never read from the input.
  test "build_env_vars mints a GITHUB_TOKEN narrowed to the referenced repository" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    integration = create(:integration, company: @company, provider: :github, status: :active, connected_by: @user)
    repo = create(:repository, integration: integration, scope: @project, full_name: "acme/api")
    session.repositories << repo
    tool_result = create(:tool_result, tool: @tool, terminal_session: session)
    fake = FakeGithub::TokenService.new(token: "tok-narrow")
    Github::TokenService.stubs(:new).returns(fake)

    strategy = build_strategy(parameters: { "REPO" => "acme/api",
                                            ContainerStrategies::CustomToolStrategy::REPOSITORY_REFERENCE => repo.id },
                              tool_result_id: tool_result.id)
    env = strategy.build_env_vars

    assert_includes env, "GITHUB_TOKEN=tok-narrow"
    assert_not env.any? { |e| e.start_with?("__AIXLE_REPOSITORY_ID=") }
    assert_equal [ "api" ], fake.calls_to(:generate_installation_token).last[:repositories]
  end

  test "build_env_vars refuses a repository the session does not have" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    tool_result = create(:tool_result, tool: @tool, terminal_session: session)
    stranger = create(:repository, scope: @project)

    strategy = build_strategy(parameters: { ContainerStrategies::CustomToolStrategy::REPOSITORY_REFERENCE => stranger.id },
                              tool_result_id: tool_result.id)

    assert_raises(ArgumentError) { strategy.build_env_vars }
  end

  private

  # Runs the command the strategy builds, in a shell, with the variables it sets.
  def run_command(parameters:)
    strategy = build_strategy(parameters: parameters)
    env = strategy.build_env_vars.to_h { |pair| pair.split("=", 2) }
    output, status = Open3.capture2(env, *strategy.build_cmd, unsetenv_others: true)
    assert status.success?, "the command failed: #{output}"
    output
  end

  def build_strategy(parameters: {}, project: nil, tool_result_id: nil)
    ContainerStrategies::CustomToolStrategy.new(
      tool: @tool, parameters: parameters,
      project: project, timeout: 300, tool_result_id: tool_result_id, gate_status_interval: 0
    )
  end
end
