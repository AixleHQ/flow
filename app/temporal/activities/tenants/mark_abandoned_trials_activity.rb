# frozen_string_literal: true

module Activities
  module Tenants
    # Daily: marks the abandoned trials for deletion, or names them in the log
    # while marking is off (Companies::AbandonedTrials).
    class MarkAbandonedTrialsActivity < Base
      def run(_input = nil)
        result = Companies::AbandonedTrials.call
        if result.marked.any?
          log(:info, "Marked #{result.marked.size} abandoned trials for deletion: #{result.marked.join(', ')}")
        end
        if result.would_mark.any?
          log(:info, "Would mark #{result.would_mark.size} abandoned trials for deletion " \
                     "(MARK_ABANDONED_TRIALS is off): #{result.would_mark.join(', ')}")
        end
        { marked: result.marked.size, would_mark: result.would_mark.size }
      end
    end
  end
end
