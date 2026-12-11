# frozen_string_literal: true

require "test_helper"

class Runners::HostModeTest < ActiveSupport::TestCase
  test "no runner is installed for host sessions before row 20f" do
    assert_not Runners::HostMode.install?(build(:runner))
  end

  test "a host session's ports are its block on the machine, the mitm port after the five, and the proxy's host port" do
    Settings.runners.stubs(:tunnel).returns(Hashie::Mash.new(host_port_base: 30_000))
    Settings.runners.stubs(:proxy).returns(Hashie::Mash.new(port: 7690, host_port_base: 20_000, host_port_span: 10_000))
    session = build_stubbed(:terminal_session, id: 1002)

    ports = Runners::HostMode.ports(session)

    assert_equal({ "tty" => 30_016, "view" => 30_017, "fs" => 30_018, "upload" => 30_019, "ide" => 30_020 }, ports["tunnel"])
    assert_equal 30_021, ports["mitm"]
    assert_equal 21_002, ports["proxy"]
  end

  test "the ports are the machine's whatever the runner's container.network" do
    Settings.runners.stubs(:tunnel).returns(Hashie::Mash.new(host_port_base: 30_000))
    runner = build_stubbed(:runner, config: { "container" => { "network" => "bridge" } })
    session = build_stubbed(:terminal_session, id: 3, runner: runner)

    assert_equal 30_024, Runners::HostMode.ports(session)["tunnel"]["tty"]
    assert_equal 7681, Runners::Infrastructure::Relay::Tunnel.ports(session)["tty"]
  end

  test "two sessions' ports never meet" do
    Settings.runners.stubs(:tunnel).returns(Hashie::Mash.new(host_port_base: 30_000))
    first = Runners::HostMode.ports(build_stubbed(:terminal_session, id: 1))
    second = Runners::HostMode.ports(build_stubbed(:terminal_session, id: 2))
    used = ->(ports) { ports["tunnel"].values + [ ports["mitm"] ] }

    assert_empty used.call(first) & used.call(second)
  end
end
