# frozen_string_literal: true

module Runners
  module Adapters
    class Coder < Provisioned
      # The one seam between the Coder runner and the Coder services
      # (docs/design/agent-runtimes/runner-layers.md §11.4). It names only
      # `::Coder::Interface` and `::Coder::Holder`, and holds no state between calls: it
      # is built from the runner's integration, and the environment's hold is identified
      # by `Holder.environment(id)`, the one coupling, by id. The errors the services
      # raise (`::Coder::Errors`) pass through; the adapter maps them.
      #
      # `exec` is the call that runs a command on a workspace, a dependency so that a
      # test records the commands instead of opening an SSH connection.
      class Workspaces
        DEFAULT_EXEC = ->(**options) { ::Coder::Interface.exec!(**options) }

        def initialize(integration:, exec: DEFAULT_EXEC)
          @integration = integration
          @exec = exec
        end

        # One non-blocking step toward a ready workspace for the environment: a
        # `Result` that is `ready?` or `pending?` and carries the workspace.
        def allocate(environment)
          ::Coder::Interface.allocate(integration: @integration, holder: holder(environment), wait: false)
        end

        # `:pending` while the workspace is being deleted, `:gone` when it is (or when the
        # environment holds none).
        def delete(environment)
          ::Coder::Interface.delete(integration: @integration, holder: holder(environment))
        end

        # The result hash of the command (`exit_code`, `stdout`, `stderr`).
        def exec!(environment, command:, timeout:, stdin_data: nil)
          options = { integration: @integration, holder: holder(environment), workspace_name: environment.external_id,
                      command: command, timeout: timeout }
          options[:stdin_data] = stdin_data if stdin_data
          @exec.call(**options)
        end

        # What `::Coder::Interface.extend_deadline` answers for the environment's workspace.
        def extend_deadline(environment, lease:, renew_below:, min_ahead:, now:)
          ::Coder::Interface.extend_deadline(integration: @integration, workspace_name: environment.external_id,
                                             lease: lease, renew_below: renew_below, min_ahead: min_ahead, now: now)
        end

        # The integration's own check of its token: `{ status: :active }` or
        # `{ status: :error, error:, message: }`.
        def test_connection
          ::Coder::Interface.integration_service(company: @integration.company, connected_by: @integration.connected_by)
                            .test(@integration)
        end

        private

        def holder(environment) = ::Coder::Holder.environment(environment.id)
      end
    end
  end
end
