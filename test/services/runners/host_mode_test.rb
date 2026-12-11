# frozen_string_literal: true

require "test_helper"

class Runners::HostModeTest < ActiveSupport::TestCase
  setup do
    @runner = create(:runner, :coder, config: { "execution_mode" => "host" })
    @environment = create(:runner_environment, runner: @runner)
    @session = create(:runner_session, environment: @environment, agent_type: "claude_code")
  end

  test "a host runner is installed for host sessions, and a container runner is not" do
    assert Runners::HostMode.install?(@runner)
    assert_not Runners::HostMode.install?(build(:runner))
    assert_not Runners::HostMode.install?(build(:runner, :coder))
  end

  test "the ports are the tunnel's five, the callback proxy's, and mitmdump's, all in the session's block" do
    ports = Runners::HostMode.ports(@session)
    tunnel = ports.fetch("tunnel")

    assert_equal Runners::Infrastructure::Relay::Tunnel.ports(@session), tunnel
    assert_equal Runners::Infrastructure::Gateway::Proxy.host_port(@session), ports["proxy_port"]
    assert_equal tunnel["tty"] + 5, ports["mitm_port"]
    assert_equal 7, [ *tunnel.values, ports["proxy_port"], ports["mitm_port"] ].uniq.size
  end

  test "the start payload carries the image, the CLI version, the home, the uid and the sudo setting" do
    payload = Runners::HostMode.start_payload(@session, image: "ghcr.io/aixlehq/flow-claude-code:1", env: { "A" => "b" })

    assert_equal "ghcr.io/aixlehq/flow-claude-code:1", payload["image"]
    assert_equal AgentRuntime.fetch("claude_code").cli_version, payload["cli_version"]
    assert_equal({ "A" => "b" }, payload["env"])
    assert_equal Agents::ClaudeCodeAdapter.new.home_dir, payload["home"]
    assert_equal 1001, payload["uid"]
    assert_equal false, payload["agent_sudo"]
    assert_equal Runners::HostMode.ports(@session).fetch("tunnel"), payload.dig("tunnel", "ports")

    @runner.update!(config: @runner.config.merge("host" => { "agent_sudo" => true }))
    sudo = Runners::HostMode.start_payload(@session.reload, image: "i", env: {})
    assert_equal true, sudo["agent_sudo"]
  end
end
