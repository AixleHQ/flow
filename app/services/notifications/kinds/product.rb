# frozen_string_literal: true

module Notifications
  module Kinds
    module Product
      # Published by Notifications::Releases, not through FanOut: it belongs to no company,
      # so a workspace's mute does not apply.
      class ReleasePublished < Kind
        kind "release.published", category: :product, label: "What's new when Aixle Flow is updated",
                                  description: "The changes you can see, listed once this installation runs a " \
                                               "new release",
                                  tone: :info, icon: :sparkles

        def title(notification)
          text("What's new in Aixle Flow ", strong(param(notification, :version)))
        end

        def meta(notification)
          earlier = versions(notification) - [ param(notification, :version) ]
          earlier.any? ? [ "Includes #{earlier.to_sentence}" ] : []
        end

        def highlights(notification) = Releases.highlights(versions(notification))

        def target_path(notification) = changelog_path(anchor: "v#{param(notification, :version)}")

        private

        def versions(notification)
          Array(param(notification, :versions)).presence || [ param(notification, :version) ]
        end
      end
    end
  end
end
