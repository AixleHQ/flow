# frozen_string_literal: true

require "test_helper"

class Activities::Inbox::PruneActivityTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
  end

  test "keeps read items for 90 days, unread ones for 180, and a removed member's not at all" do
    kept = [
      create(:notification, user: @user, company: @company, last_occurred_at: 179.days.ago),
      create(:notification, :read, user: @user, company: @company, last_occurred_at: 89.days.ago),
      create(:notification, user: @user, company: @company)
    ]
    create(:notification, :read, user: @user, company: @company, last_occurred_at: 91.days.ago)
    create(:notification, :archived, user: @user, company: @company, last_occurred_at: 91.days.ago)
    create(:notification, user: @user, company: @company, last_occurred_at: 181.days.ago)
    former = create(:user, company: @company)
    create(:notification, user: former, company: @company)
    former.company_memberships.update_all(state: "revoked")
    kept << create(:notification, :release, user: @user)
    create(:notification, :release, :read, user: @user, last_occurred_at: 91.days.ago)

    result = run_activity(Activities::Inbox::PruneActivity)

    assert_equal({ handled: 3, unread: 1, former_members: 1 }, result.symbolize_keys.transform_values(&:to_i))
    assert_equal kept.map(&:id).sort, Notification.pluck(:id).sort
  end
end
