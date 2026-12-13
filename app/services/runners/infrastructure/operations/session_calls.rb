# frozen_string_literal: true

module Runners
  module Infrastructure
    module Operations
      # The calls that start and stop a session's container on a runner, and what the agent's
      # strategy needs to know of where its commands run. Which ops they are follows the
      # runner's execution mode (runner-host-mode.md §5.1): `container.start` and
      # `container.stop` in a container, `host.start` and `host.stop` on the workspace's machine.
      # The container runtime asks here and knows nothing of the mode.
      module SessionCalls
        # `op` and `payload` are what is enqueued. `container_name` is the platform's name for
        # the session's container, which no answer of the runner replaces. `confirm_name` is
        # decided once, in `start_request`: whether the runner's answer must repeat that name
        # (`container.start` answers with the name it gave).
        Request = Struct.new(:op, :payload, :container_name, :confirm_name) do
          # The name of the session's container once the op succeeded. When the request asked
          # for the name to be confirmed, another one in the answer is an error.
          def started_name(outcome)
            return container_name unless confirm_name
            return container_name if container_name && outcome.data["name"].to_s == container_name

            raise RuntimeError, "container.start answered the container #{outcome.data['name'].inspect}, " \
                                "not the session's #{container_name.inspect}"
          end
        end

        module_function

        def start_request(session, spec)
          name = container_name(session)
          if Gateway::HostMode.session?(session)
            payload = Gateway::HostMode.start_payload(session, image: ContainerStart.image(session),
                                                               env: ContainerStart.env(session, spec))
            Request.new("host.start", payload, name, false)
          else
            Request.new("container.start", ContainerStart.payload(session, spec), name, true)
          end
        end

        def stop_op(session) = Gateway::HostMode.session?(session) ? "host.stop" : "container.stop"

        # The name `container.start` gives the session's container, on the machine the session holds.
        def container_name(session)
          environment = RunnerEnvironment.held_by(session)
          environment && "aixle-#{environment.key}-#{session.id}"
        end

        # The shell the agent's tmux pane starts its process through. In host mode the tmux
        # server is in the support container, and only the pane's host shell runs a command on
        # the machine.
        def pane_shell(session) = Gateway::HostMode.session?(session) ? Gateway::HostMode::PANE_SHELL : "bash"

        # `path`, a file the session wrote with `write_file`, as a word of the shell that
        # `exec` runs. In host mode the file is on the machine, which the support container
        # sees under its root (AIXLE_HOST_ROOT, /host).
        def exec_path(session, path)
          Gateway::HostMode.session?(session) ? "\"${AIXLE_HOST_ROOT:-/host}\"#{path}" : path
        end
      end
    end
  end
end
