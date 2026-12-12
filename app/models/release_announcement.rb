# frozen_string_literal: true

# A Flow release this installation has told its people about (Notifications::Releases). One row
# per announced version; `versions` are the changelog sections the announcement covered.
class ReleaseAnnouncement < ApplicationRecord
  validates :version, presence: true, uniqueness: true

  def self.latest_version
    pluck(:version).max_by { |version| Gem::Version.new(version) }
  end
end
