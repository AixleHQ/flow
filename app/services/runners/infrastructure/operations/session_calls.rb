# frozen_string_literal: true

module Runners
  module Infrastructure
    module Operations
      # The calls that start and stop a session's container on a runner. Which ops they are
      # follows the runner's execution mode (runner-host-mode.md §5.1): `container.start` and
      # `container.stop` in a container, `host.start` and `host.stop` on the workspace's machine.
      # The container runtime asks here and knows nothing of the mode.
      module SessionCalls
        # `op` and `payload` are what is enqueued. `container_name(outcome)` is the name of the
        # session's container once the op succeeded.
        Request = Struct.new(:op, :payload, :reader) do
          def container_name(outcome) = reader.call(outcome)
        end

        module_function

        # `image` and `env` feed the `host.start` payload; `container_payload` builds the
        # `container.start` one, only when that op is the one sent. `container_name` is the
        # platform's name for the session's container, which no answer of the runner replaces.
        def start_request(session, image:, env:, container_name:, container_payload:)
          if Gateway::HostMode.session?(session)
            payload = Gateway::HostMode.start_payload(session, image: image, env: env)
            Request.new("host.start", payload, ->(_outcome) { container_name })
          else
            Request.new("container.start", container_payload.call, ->(outcome) { confirmed_name(container_name, outcome) })
          end
        end

        def stop_op(session) = Gateway::HostMode.session?(session) ? "host.stop" : "container.stop"

        def confirmed_name(expected, outcome)
          return expected if expected && outcome.data["name"].to_s == expected

          raise RuntimeError, "container.start answered the container #{outcome.data['name'].inspect}, " \
                              "not the session's #{expected.inspect}"
        end
        private_class_method :confirmed_name
      end
    end
  end
end
