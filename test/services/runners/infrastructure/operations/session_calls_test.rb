# frozen_string_literal: true

require "test_helper"

class Runners::Infrastructure::Operations::SessionCallsTest < ActiveSupport::TestCase
  SessionCalls = Runners::Infrastructure::Operations::SessionCalls

  setup do
    @spec = { env_vars: [ "A=b" ], host_config: {}, privilege_escalation: false }
    @container = held_session(create(:runner, :manual))
    @host = held_session(create(:runner, :coder, config: { "execution_mode" => "host" }))
  end

  test "a container session starts and stops with the container ops, and its payload is the container's" do
    request = SessionCalls.start_request(@container, @spec)

    assert_equal "container.start", request.op
    assert_equal %w[env image mounts network pid privilege_escalation proxy_port resources tunnel workspace_volume],
                 request.payload.keys.sort
    assert_equal "container.stop", SessionCalls.stop_op(@container)
  end

  test "a host session starts and stops with the host ops, and its payload is the host's" do
    request = SessionCalls.start_request(@host, @spec)

    assert_equal "host.start", request.op
    assert_not request.payload.key?("mounts")
    assert_equal "b", request.payload.dig("env", "A")
    assert_equal "host.stop", SessionCalls.stop_op(@host)
  end

  test "the request names the session's container in both modes" do
    [ @container, @host ].each do |session|
      assert_equal "aixle-#{RunnerEnvironment.held_by(session).key}-#{session.id}", SessionCalls.start_request(session, @spec).container_name
    end
  end

  test "a container.start answer naming another container is refused, a host.start answer is not read" do
    request = SessionCalls.start_request(@container, @spec)
    answer = Struct.new(:data)

    assert request.confirm_name
    assert_equal request.container_name, request.started_name(answer.new({ "name" => request.container_name }))
    assert_raises(RuntimeError) { request.started_name(answer.new({ "name" => "other" })) }
    host = SessionCalls.start_request(@host, @spec)
    assert_not host.confirm_name
    assert_equal host.container_name, host.started_name(answer.new({}))
  end

  test "the request carries the decision: started_name does not look at the op" do
    answer = Struct.new(:data).new({ "name" => "other" })

    assert_raises(RuntimeError) { SessionCalls::Request.new("any.op", {}, "mine", true).started_name(answer) }
    assert_equal "mine", SessionCalls::Request.new("container.start", {}, "mine", false).started_name(answer)
  end

  test "the pane's shell and the path of a file the session wrote follow the mode" do
    assert_equal "bash", SessionCalls.pane_shell(@container)
    assert_equal "/opt/aixle/host-bin/host-shell", SessionCalls.pane_shell(@host)
    assert_equal "/tmp/x", SessionCalls.exec_path(@container, "/tmp/x")
    assert_equal '"${AIXLE_HOST_ROOT:-/host}"/tmp/x', SessionCalls.exec_path(@host, "/tmp/x")
  end

  private

  def held_session(runner)
    environment = create(:runner_environment, runner: runner, state: :idle)
    create(:runner_session, :holding, environment: environment, agent_type: "claude_code")
  end
end
