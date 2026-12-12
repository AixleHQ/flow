# frozen_string_literal: true

module Activities
  module Inbox
    # Tells everyone what changed once this installation runs a new release
    # (Notifications::Releases). Runs on a schedule, so the first worker on the new
    # version announces it; a version already announced does nothing.
    class AnnounceReleaseActivity < Base
      def run(_input = nil)
        announcement = Notifications::Releases.announce!
        return { announced: false } unless announcement

        log(:info, "Announced #{announcement.version} (#{announcement.versions.join(', ')}) " \
                   "to #{announcement.notified_count} people")
        { announced: true, version: announcement.version, notified_count: announcement.notified_count }
      end
    end
  end
end
