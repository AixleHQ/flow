# frozen_string_literal: true

module Runners
  # The wait and refusal reasons that every runner type shares
  # (docs/design/agent-runtimes/runner-layers.md §8). Plain data with no
  # dependency, so a model (SessionAdmission) may read it.
  module Reasons
    # The runner has nothing that can take a session (`runner_unreachable`): no
    # environment registered, every one failed, or every registered one offline.
    UNREACHABLE = "runner_unreachable"
    # The runner is deleted, revoked or disabled, or the company has no external runners.
    UNAVAILABLE = "runner_unavailable"
    # The project may not use the runner.
    FORBIDDEN = "runner_forbidden"
    # The wait reason of ContainerRuntime::CapacityError when no environment can
    # take the session and none can be made (SessionAdmission::WAIT_REASONS).
    CAPACITY = "runner_capacity"
    # The wait reason while the platform brings the session's environment up.
    PROVISIONING = "runner_provisioning"

    # What a launch may be refused with.
    LAUNCH_REFUSALS = [ UNAVAILABLE, FORBIDDEN, UNREACHABLE ].freeze
  end
end
