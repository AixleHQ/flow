# frozen_string_literal: true

require "test_helper"

# Runners::Infrastructure::Gateway::InstallScript (docs/design/agent-runtimes/add-machine.md §3.4):
# the rendering alone, without a request. The script run under a fake PATH is in
# RunnerGatewayMachineInstallTest.
class Runners::Infrastructure::Gateway::InstallScriptTest < ActiveSupport::TestCase
  test "it writes the version, the gateway and each digest" do
    script = Runners::Infrastructure::Gateway::InstallScript.render(
      version: "1.5.0", gateway_url: "https://flow.example",
      digests: { "linux-amd64" => "a" * 64, "linux-arm64" => "b" * 64 }
    )

    assert_includes script, "version=1.5.0\n"
    assert_includes script, "gateway=https://flow.example\n"
    assert_includes script, "linux-amd64) expected=#{'a' * 64} ;;"
    assert_includes script, "linux-arm64) expected=#{'b' * 64} ;;"
  end

  test "a value is written with shell escaping" do
    script = Runners::Infrastructure::Gateway::InstallScript.render(
      version: "1.5.0", gateway_url: "https://x.example/'; id", digests: { "linux-amd64" => "a" * 64 }
    )

    assert_includes script, "gateway=#{Shellwords.escape("https://x.example/'; id")}\n"
    assert_not_includes script, "gateway=https://x.example/'; id"
  end

  # The whole script against a golden file, so a change to it is a change to the file in the
  # same pull request (runner-host-mode.md §3.7, row 20c).
  GOLDEN = Rails.root.join("test/fixtures/files/runners/machine-install.sh")

  test "the script is the golden file" do
    script = Runners::Infrastructure::Gateway::InstallScript.render(
      version: "0.7.0", gateway_url: "https://flow.example.test",
      digests: { "linux-amd64" => "a" * 64, "linux-arm64" => "b" * 64 }
    )

    assert_equal GOLDEN.read, script
  end

  test "the script accepts --host-sessions and passes it to configure and to service install" do
    script = Runners::Infrastructure::Gateway::InstallScript.render(
      version: "0.7.0", gateway_url: "https://flow.example.test", digests: { "linux-amd64" => "a" * 64 }
    )

    assert_includes script, "--host-sessions)\n      host_sessions=1"
    assert_includes script, %([ "$host_sessions" -eq 0 ] || set -- "$@" --host-sessions)
    assert_includes script, %("$tmp/aixle-runner" service install --host-sessions)
  end
end
