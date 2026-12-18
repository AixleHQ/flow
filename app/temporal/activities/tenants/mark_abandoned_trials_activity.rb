# frozen_string_literal: true

module Activities
  module Tenants
    # Daily: marks the abandoned trials for deletion (Companies::AbandonedTrials).
    class MarkAbandonedTrialsActivity < Base
      def run(_input = nil)
        marked = Companies::AbandonedTrials.call
        log(:info, "Marked #{marked.size} abandoned trials for deletion: #{marked.join(', ')}") if marked.any?
        { marked: marked.size }
      end
    end
  end
end
