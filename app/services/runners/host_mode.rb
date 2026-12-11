# frozen_string_literal: true

module Runners
  # What the platform knows of the `host` execution mode on Coder
  # (docs/design/agent-runtimes/runner-host-mode.md): the agent CLI runs on the workspace's
  # machine, and the services run in one support container beside it. The mode is a key of
  # the runner's config, set when the runner is created and never changed
  # (Core::Management.save), so a runner and its machines cannot disagree.
  module HostMode
    # The services' ports are the five of the tunnel's block; the support container's
    # mitmdump takes the next one (Infrastructure::Relay::Tunnel::BLOCK reserves eight).
    MITM_PORT_OFFSET = 5
    UID = 1001

    module_function

    # Whether the runner's workspaces are installed with `--host-sessions`.
    def install?(runner) = runner.host_mode?

    # The ports of a host session, which `host.start` checks are free: the tunnel's five, the
    # callback proxy's and mitmdump's, all on the machine's 127.0.0.1.
    def ports(session)
      tunnel = Infrastructure::Relay::Tunnel.ports(session)
      {
        "tunnel" => tunnel,
        "proxy_port" => Infrastructure::Gateway::Proxy.port(session),
        "mitm_port" => tunnel.fetch("tty") + MITM_PORT_OFFSET
      }
    end

    # The payload of `host.start` (runner-host-mode.md §5.1). `image` is the one the runner
    # pulls for the session, which also names the CLI's source; `env` carries the session's
    # secrets and exists only in this op.
    def start_payload(session, image:, env:)
      ports = ports(session)
      adapter = AgentCredentialsService.for(session.agent_type).adapter
      {
        "image" => image,
        "cli_version" => AgentRuntime.fetch(session.agent_type).cli_version,
        "env" => env,
        "home" => adapter.home_dir,
        "uid" => UID,
        "ports" => ports["tunnel"].merge("mitm" => ports["mitm_port"], "proxy" => ports["proxy_port"]),
        "mitm_port" => ports["mitm_port"],
        "proxy_port" => ports["proxy_port"],
        "tunnel" => { "ports" => ports["tunnel"] },
        "agent_sudo" => Infrastructure::ConfigSchema.value(session.runner.config, "host.agent_sudo") == true
      }
    end
  end
end
