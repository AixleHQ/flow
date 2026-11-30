# frozen_string_literal: true

module Runners
  # The errors that every runner type and every layer shares
  # (docs/design/agent-runtimes/runner-layers.md §8).
  module Errors
    # The runner has no environment that can take a session
    # (DESIGN.md §8, `runner_unreachable`).
    class NoEnvironment < StandardError
      def reason = Reasons::UNREACHABLE
    end

    # The session's environment is not ready yet: the phase keeps its
    # reservation and tries again (`capacity_wait`, 30 s later).
    class Pending < ContainerRuntime::CapacityError
      def initialize(message)
        super(message, reason: Reasons::PROVISIONING)
      end
    end

    # The platform could not make an environment ready for a session: the
    # machine was refused, failed to build, failed the runner's checks, or did not
    # check in in time (runner-coder.md §5.2). The message is for people and
    # reaches the session. RunnerRuntime#create_container turns it into a
    # CreateRefusedError, so the phase fails as non-retryable and the cleanup
    # runs. A lack of capacity is not a ProvisionError: it is a
    # ContainerRuntime::CapacityError, and the session waits.
    class ProvisionError < StandardError; end

    # An action that makes no sense for a runner type, such as Rebuild on a
    # `manual` runner (runner-coder.md §7.4). The UI hides the action by the
    # type's capabilities, so a user does not reach it.
    class UnsupportedOperation < StandardError; end

    # A runner that may not be launched on: deleted, revoked or disabled, or one
    # the project may not use. `reason` is one of Reasons::LAUNCH_REFUSALS.
    class Refused < StandardError
      attr_reader :reason

      def initialize(reason, message)
        @reason = reason
        super(message)
      end
    end

    # A method that does IO was called with a transaction open
    # (runner-layers.md §7.1 rule 3).
    class InTransaction < StandardError; end

    # An environment event the state does not allow
    # (Infrastructure::Store::Environments.apply!, runner-layers.md §6.2).
    class InvalidTransition < StandardError; end
  end
end
