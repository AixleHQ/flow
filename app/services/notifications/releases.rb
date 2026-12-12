# frozen_string_literal: true

module Notifications
  # Tells everyone on this installation what changed once it runs a new release: one Inbox item a
  # person, listing the user-facing entries of the bundled CHANGELOG.md since the release last
  # announced here (docs/design/notifications.md §14).
  module Releases
    KIND = "release.published"
    STABLE = /\A\d+\.\d+\.\d+\z/
    BATCH = 1_000
    SUMMARY_LENGTH = 240
    # The superadmin area: its changes reach the platform's operators, not the people it tells.
    SKIPPED_AREAS = %w[Admin].freeze

    module_function

    # Announces `version` unless it is not a stable release or not newer than the last one
    # announced. The first announcement covers `version` alone; a later one also covers the
    # releases this installation skipped. Returns the announcement, or nil when there was none.
    def announce!(version: Settings.app.version.to_s, changelog: bundled)
      return nil unless version.match?(STABLE)

      last = ReleaseAnnouncement.latest_version
      return nil if last && Gem::Version.new(version) <= Gem::Version.new(last)

      versions = versions_since(changelog, last, version)
      ReleaseAnnouncement.transaction do
        announcement = ReleaseAnnouncement.create!(version: version, versions: versions)
        count = highlights(versions, changelog: changelog).any? ? deliver(announcement) : 0
        announcement.update!(notified_count: count)
        announcement
      end
    rescue ActiveRecord::RecordNotUnique
      nil
    end

    # The entries of these versions that carry a product area, newest version first, each
    # shortened to its first sentence. Entries without an area are for operators and
    # contributors (docs/product/changelog-product-areas.md).
    def highlights(versions, changelog: bundled)
      by_version = changelog.releases.index_by { |release| release[:version] }
      Array(versions).flat_map do |version|
        Array(by_version[version]&.fetch(:changes)).flat_map { |change| change[:entries] }
                                                   .select { |entry| entry[:area] && SKIPPED_AREAS.exclude?(entry[:area]) }
                                                   .map { |entry| { area: entry[:area], text: summary(entry[:text]) } }
      end
    end

    # A sentence ends before a capital, or before code or bold, which may start lowercase.
    # An entry that starts with code keeps its case: `list_assets` is a name.
    def summary(text)
      sentence = text[/\A.+?[.!?](?=\s+(?:[[:upper:]]|`|\*\*)|\s*\z)/m] || text
      plain = sentence.gsub(/\[([^\]]+)\]\([^)\s]+\)/, '\1').gsub(/\*\*|__|`/, "").squish
      plain = plain.sub(/\A[[:lower:]]/, &:upcase) unless sentence.start_with?("`")
      plain.truncate(SUMMARY_LENGTH, separator: " ")
    end

    def bundled
      @bundled ||= Changelog.new(OpenSourceRepository::BUNDLED_CHANGELOG.read)
    end

    def versions_since(changelog, last, version)
      current = Gem::Version.new(version)
      floor = last && Gem::Version.new(last)
      changelog.released_versions.select do |released|
        next false unless released.match?(STABLE)

        candidate = Gem::Version.new(released)
        floor ? candidate > floor && candidate <= current : candidate == current
      end
    end

    def deliver(announcement)
      now = Time.current
      params = { "version" => announcement.version, "versions" => announcement.versions }
      recipients.in_batches(of: BATCH).sum do |batch|
        user_ids = batch.pluck(:id)
        Notification.insert_all!(user_ids.map do |user_id|
          { user_id: user_id, kind: KIND, subject_type: ReleaseAnnouncement.polymorphic_name,
            subject_id: announcement.id, params: params, last_occurred_at: now, created_at: now, updated_at: now }
        end)
        Notifications.broadcast(user_ids)
        user_ids.size
      end
    end

    def recipients
      User.authenticatable.where(id: CompanyMembership.active.select(:user_id))
          .where.not(id: NotificationPreference.where(kind: KIND, enabled: false).select(:user_id))
    end
  end
end
