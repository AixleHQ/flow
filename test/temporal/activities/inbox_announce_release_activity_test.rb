# frozen_string_literal: true

require "test_helper"

class Activities::Inbox::AnnounceReleaseActivityTest < ActiveSupport::TestCase
  test "a build that is not a stable release announces nothing" do
    create(:user, :with_company)

    result = run_activity(Activities::Inbox::AnnounceReleaseActivity)

    assert_equal({ "announced" => false }, result.stringify_keys)
    assert_not ReleaseAnnouncement.exists?
    assert_not Notification.exists?
  end
end
