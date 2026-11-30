# frozen_string_literal: true

module Activities
  module Session
    # Daily: destroys the sessions of deleted projects once their runtime is released
    # (Sessions::DetachedPurge).
    class PurgeDetachedActivity < Base
      def run(_input = nil)
        result = Sessions::DetachedPurge.call
        log(:info, "Purged #{result[:purged]} sessions of deleted projects, #{result[:pending]} still releasing")
        result
      end
    end
  end
end
