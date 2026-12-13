# frozen_string_literal: true

module Runners
  module Infrastructure
    module Gateway
      # What the platform knows of the `host` execution mode on Coder
      # (docs/design/agent-runtimes/runner-host-mode.md): whether a runner's workspaces are
      # installed to host sessions themselves, and the ports of a host session.
      #
      # A runner's `execution_mode` key (Core::Management.save keeps it from changing) decides
      # whether its workspaces are installed with `--host-sessions` and its sessions start with
      # `host.start`.
      module HostMode
        # Where the support container's mitmdump listens in the session's block of tunnel
        # ports: the sixth port, after the five surfaces (Relay::Tunnel::BLOCK reserves eight).
        MITM_OFFSET = Relay::Tunnel::SURFACES.size

        # The pane's shell inside the support container (the runner's `host.PaneShell`). It enters
        # the machine's namespaces and becomes the agent's user, so a command given to tmux
        # runs on the machine, not in the support container, only when it goes through it.
        PANE_SHELL = "/opt/aixle/host-bin/host-shell"

        module_function

        # Whether the runner's workspaces are installed with `--host-sessions`.
        def install?(runner) = enabled?(runner)

        # Whether the runner runs the agent CLI on the workspace's machine, not in a session
        # container. The mode is fixed when the runner is created. The one place that reads it.
        def enabled?(runner) = ConfigSchema.value(runner&.config || {}, "execution_mode") == "host"

        # Whether the session's runner is in `host` mode.
        def session?(session) = enabled?(session&.runner)

        # The ports `host.start` carries (runner-host-mode.md §3.4): the tunnel's five, the
        # mitm port beside them in the session's block, and the callback proxy's port on
        # the machine. The support container shares the machine's network, so they are
        # the machine's ports whatever the runner's `container.network`.
        #
        #   Runners::Infrastructure::Gateway::HostMode.ports(session)
        #   # => {"tunnel" => {"tty" => 30008, "view" => 30009, "fs" => 30010, "upload" => 30011, "ide" => 30012},
        #   #     "mitm" => 30013, "proxy" => 20001}
        def ports(session)
          {
            "tunnel" => Relay::Tunnel.host_ports(session),
            "mitm" => Relay::Tunnel.block_start(session) + MITM_OFFSET,
            "proxy" => Proxy.host_port(session)
          }
        end

        # The payload of `host.start` (PROTOCOL.md §6.6). `image` is the one the runner pulls for
        # the session, which also names the CLI's source; `env` carries the session's secrets and
        # exists only in this op. A value the runner refuses as an explicit null (`cli_version`)
        # is left out when absent.
        def start_payload(session, image:, env:)
          ports = ports(session)
          adapter = AgentCredentialsService.for(session.agent_type).adapter
          {
            "image" => image,
            "cli_version" => AgentRuntime.fetch(session.agent_type).cli_version,
            "env" => env,
            "home" => adapter.home_dir,
            "mitm_port" => ports.fetch("mitm"),
            "proxy_port" => ports.fetch("proxy"),
            "tunnel" => { "ports" => ports.fetch("tunnel") },
            "agent_sudo" => ConfigSchema.value(session.runner.config, "host.agent_sudo") == true
          }.compact
        end
      end
    end
  end
end
