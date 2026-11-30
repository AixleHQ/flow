# frozen_string_literal: true

module Runners
  module Infrastructure
    module Store
      # Whether a runner's status lets a session launch on it (DESIGN.md §3.4, §8).
      # Shared by the launch check and by the start path, which refuse a retired
      # runner with the same words.
      module RunnerStatus
        module_function

        # Raises Errors::Refused for a runner that is deleted, revoked or disabled.
        # `pick_from` names where another runner is picked, for the message.
        def check!(runner, pick_from)
          if runner.deleted?
            raise Errors::Refused.new(Reasons::UNAVAILABLE, "Runner \"#{runner.name}\" is deleted. Pick another runner #{pick_from}.")
          elsif runner.revoked?
            raise Errors::Refused.new(Reasons::UNAVAILABLE, "Runner \"#{runner.name}\" is revoked. Pick another runner #{pick_from}.")
          elsif runner.disabled?
            raise Errors::Refused.new(Reasons::UNAVAILABLE,
                                      "Runner \"#{runner.name}\" is disabled. Re-enable it or pick another runner #{pick_from}.")
          end
        end
      end
    end
  end
end
