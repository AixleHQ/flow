# frozen_string_literal: true

module Runners
  # What the platform knows of the `host` execution mode on Coder
  # (docs/design/agent-runtimes/runner-host-mode.md): whether a runner's workspaces are
  # installed to host sessions themselves, and the ports of a host session.
  #
  # `install?` is false for every runner until row 20f declares the `execution_mode`
  # key and reads it here, so no workspace is installed with `--host-sessions` before
  # then.
  module HostMode
    # Where the support container's mitmdump listens in the session's block of tunnel
    # ports: the sixth port, after the five surfaces (Relay::Tunnel::BLOCK reserves eight).
    MITM_OFFSET = Infrastructure::Relay::Tunnel::SURFACES.size

    module_function

    # Whether the runner's workspaces are installed with `--host-sessions`.
    def install?(_runner) = false

    # The ports `host.start` carries (runner-host-mode.md §3.4): the tunnel's five, the
    # mitm port beside them in the session's block, and the callback proxy's port on
    # the machine. The support container shares the machine's network, so they are
    # the machine's ports whatever the runner's `container.network`.
    #
    #   Runners::HostMode.ports(session)
    #   # => {"tunnel" => {"tty" => 30008, "view" => 30009, "fs" => 30010, "upload" => 30011, "ide" => 30012},
    #   #     "mitm" => 30013, "proxy" => 20001}
    def ports(session)
      {
        "tunnel" => Infrastructure::Relay::Tunnel.host_ports(session),
        "mitm" => Infrastructure::Relay::Tunnel.block_start(session) + MITM_OFFSET,
        "proxy" => Infrastructure::Gateway::Proxy.host_port(session)
      }
    end
  end
end
