# frozen_string_literal: true

require "test_helper"

class Notifications::InboxTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
  end

  test "shows the person's items from companies and projects they can still reach" do
    mine = create(:notification, user: @user, company: @company, project: @project)
    personal = create(:notification, user: @user, company: @company, kind: "membership.role_changed")
    create(:notification, user: create(:user, company: @company), company: @company)
    create(:notification, :archived, user: @user, company: @company)
    lost = create(:notification, user: @user, company: @company,
                                 project: create(:project, company: @company, owner: create(:user, company: @company)))
    left = create(:company)
    create(:company_membership, :revoked, user: @user, company: left)
    gone = create(:notification, user: @user, company: left)

    visible = Notifications::Inbox.visible(@user)

    assert_equal [ mine, personal ].map(&:id).sort, visible.pluck(:id).sort
    assert_not_includes visible.pluck(:id), lost.id
    assert_not_includes visible.pluck(:id), gone.id
  end

  test "tabs and filters narrow the list, newest first" do
    old = create(:notification, user: @user, company: @company, project: @project, last_occurred_at: 2.days.ago)
    newer = create(:notification, user: @user, company: @company, last_occurred_at: 1.hour.ago)
    read = create(:notification, :read, user: @user, company: @company, project: @project)
    action = create(:notification, user: @user, company: @company, project: @project, kind: "run.paused_on_login")
    create(:notification, user: @user, company: @company, project: @project, kind: "run.paused_on_login",
                          resolved_at: Time.current)

    assert_equal [ action, read, newer, old ].map(&:id),
                 Notifications::Inbox.filtered(@user).where(id: [ old, newer, read, action ]).pluck(:id)
    assert_not_includes Notifications::Inbox.filtered(@user, tab: "unread").pluck(:id), read.id
    assert_equal [ action.id ], Notifications::Inbox.filtered(@user, tab: "needs_action").pluck(:id)
    assert_not_includes Notifications::Inbox.filtered(@user, project_id: @project.id).pluck(:id), newer.id
  end

  test "counts stop at the cap the sidebar shows as 99+" do
    item = attributes_for(:notification).slice(:kind, :params, :last_occurred_at)
    Notification.insert_all(Array.new(101) { item.merge(user_id: @user.id, company_id: @company.id) })

    assert_equal 100, Notifications::Inbox.unread_count(@user)
  end

  test "mark all read reads only what the filter shows" do
    in_project = create(:notification, user: @user, company: @company, project: @project)
    elsewhere = create(:notification, user: @user, company: @company)

    assert_equal 1, Notifications::Inbox.mark_all_read(@user, project_id: @project.id)

    assert_not in_project.reload.unread?
    assert elsewhere.reload.unread?
  end
end
