# frozen_string_literal: true

module Activities
  module RunnerMachines
    # The reset of the machines that a stale session still holds
    # (docs/design/agent-runtimes/DESIGN.md §5.3), once a minute
    # (Runners::Interface.sweep_abandoned!). Usually it finds nothing. The same
    # schedule recovers the retirement of a runner that stopped between its two steps
    # (Runners::Interface.finish_pending_retirements!).
    class SettleAbandonedActivity < Base
      def run(_input = nil)
        counts = ::Runners::Interface.sweep_abandoned!
        # The second step of a runner's retirement, recovered after a crash between its two
        # steps (runner-layers.md §7.4).
        retired = ::Runners::Interface.finish_pending_retirements!
        Rails.logger.info("[SettleAbandonedActivity] finished the retirement of #{retired} runner(s)") if retired.positive?
        counts
      end
    end
  end
end
