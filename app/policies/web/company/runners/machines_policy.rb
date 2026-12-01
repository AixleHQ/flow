# frozen_string_literal: true

module Web
  module Company
    module Runners
      # A machine of a company runner: the policy that guards the runner's
      # update and revoke (docs/design/agent-runtimes/DESIGN.md §3.2).
      class MachinesPolicy < Web::Company::RunnersPolicy
        # Revoke and Rebuild are the runner's own rules (`revoke?`, `rebuild?`).
      end
    end
  end
end
