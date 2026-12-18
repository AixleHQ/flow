# frozen_string_literal: true

module Activities
  module Tenants
    # Daily: destroys the companies whose time pending deletion is up (Companies::Purge).
    class PurgePendingDeletionActivity < Base
      def run(_input = nil)
        result = Companies::Purge.call
        log(:info, "Deleted #{result.purged.size} companies pending deletion, kept #{result.held.size} for now")
        { purged: result.purged.size, held: result.held.size }
      end
    end
  end
end
