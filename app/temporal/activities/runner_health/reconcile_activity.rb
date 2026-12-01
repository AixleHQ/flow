# frozen_string_literal: true

module Activities
  module RunnerHealth
    # The minutely pass over the environments the platform made, after the health check
    # (Runners::Interface.reconcile!, docs/design/agent-runtimes/runner-coder.md §11).
    class ReconcileActivity < Base
      def run(_input = nil)
        ::Runners::Interface.reconcile!
      end
    end
  end
end
