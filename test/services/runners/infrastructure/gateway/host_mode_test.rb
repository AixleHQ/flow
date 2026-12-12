# frozen_string_literal: true

require "test_helper"

class Runners::Infrastructure::Gateway::HostModeTest < ActiveSupport::TestCase
  setup do
    @runner = create(:runner, :coder, config: { "execution_mode" => "host" })
    @environment = create(:runner_environment, runner: @runner)
    @session = create(:runner_session, environment: @environment, agent_type: "claude_code")
  end

  test "a host runner is installed for host sessions, and a container runner is not" do
    assert Runners::Infrastructure::Gateway::HostMode.install?(@runner)
    assert_not Runners::Infrastructure::Gateway::HostMode.install?(build(:runner))
    assert_not Runners::Infrastructure::Gateway::HostMode.install?(build(:runner, :coder))
  end

  test "the start payload is the host.start table of the protocol" do
    payload = Runners::Infrastructure::Gateway::HostMode.start_payload(@session, image: "ghcr.io/aixlehq/flow-claude-code:1", env: { "A" => "b" })
    ports = Runners::Infrastructure::Gateway::HostMode.ports(@session)

    assert_equal %w[agent_sudo cli_version env home image mitm_port proxy_port tunnel], payload.keys.sort
    assert_equal "ghcr.io/aixlehq/flow-claude-code:1", payload["image"]
    assert_equal AgentRuntime.fetch("claude_code").cli_version, payload["cli_version"]
    assert_equal({ "A" => "b" }, payload["env"])
    assert_equal Agents::ClaudeCodeAdapter.new.home_dir, payload["home"]
    assert_equal ports["mitm"], payload["mitm_port"]
    assert_equal ports["proxy"], payload["proxy_port"]
    assert_equal({ "ports" => ports["tunnel"] }, payload["tunnel"])
    assert_not payload["agent_sudo"]

    @runner.update!(config: @runner.config.merge("host" => { "agent_sudo" => true }))
    sudo = Runners::Infrastructure::Gateway::HostMode.start_payload(@session.reload, image: "i", env: {})
    assert sudo["agent_sudo"]
  end

  test "an absent CLI version is left out of the payload, not sent as null" do
    AgentRuntime.stubs(:fetch).returns(stub(cli_version: nil))

    assert_not Runners::Infrastructure::Gateway::HostMode.start_payload(@session, image: "i", env: {}).key?("cli_version")
  end

  test "a host session's ports are its block on the machine, the mitm port after the five, and the proxy's host port" do
    Settings.runners.stubs(:tunnel).returns(Hashie::Mash.new(host_port_base: 30_000))
    Settings.runners.stubs(:proxy).returns(Hashie::Mash.new(port: 7690, host_port_base: 20_000, host_port_span: 10_000))
    session = build_stubbed(:terminal_session, id: 1002)

    ports = Runners::Infrastructure::Gateway::HostMode.ports(session)

    assert_equal({ "tty" => 30_016, "view" => 30_017, "fs" => 30_018, "upload" => 30_019, "ide" => 30_020 }, ports["tunnel"])
    assert_equal 30_021, ports["mitm"]
    assert_equal 21_002, ports["proxy"]
  end

  test "the ports are the machine's whatever the runner's container.network" do
    Settings.runners.stubs(:tunnel).returns(Hashie::Mash.new(host_port_base: 30_000))
    runner = build_stubbed(:runner, config: { "container" => { "network" => "bridge" } })
    session = build_stubbed(:terminal_session, id: 3, runner: runner)

    assert_equal 30_024, Runners::Infrastructure::Gateway::HostMode.ports(session)["tunnel"]["tty"]
    assert_equal 7681, Runners::Infrastructure::Relay::Tunnel.ports(session)["tty"]
  end

  test "two sessions' ports never meet" do
    Settings.runners.stubs(:tunnel).returns(Hashie::Mash.new(host_port_base: 30_000))
    first = Runners::Infrastructure::Gateway::HostMode.ports(build_stubbed(:terminal_session, id: 1))
    second = Runners::Infrastructure::Gateway::HostMode.ports(build_stubbed(:terminal_session, id: 2))
    used = ->(ports) { ports["tunnel"].values + [ ports["mitm"] ] }

    assert_empty used.call(first) & used.call(second)
  end
end
