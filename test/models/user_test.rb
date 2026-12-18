# frozen_string_literal: true

require "test_helper"

class UserTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
  end

  # NOTE: onboarding predicates (can_complete_onboarding?, needs_agent_setup?,
  # viewer/agent gates) are per COMPANY and live on CompanyMembership — see
  # MembershipOnboardingStateMachineTest and CompanyMembershipTest.

  # === email domain no longer constrains identity (invite-any-domain) ===

  test "any-role user with mismatched email domain saves" do
    user = build(:user, email: "client@external-domain.com")
    assert user.valid?, user.errors.full_messages.to_sentence
    create(:company_membership, user: user.tap(&:save!), company: @company)
    assert user.reload.valid?
  end

  test "an email whose domain has no dot is invalid" do
    user = build(:user, email: "x@2005")
    assert_not user.valid?
    assert_includes user.errors[:email], "is invalid"
  end

  test "a malformed email reports a single error" do
    user = build(:user, email: "foo")
    assert_not user.valid?
    assert_equal [ "is invalid" ], user.errors[:email]
  end

  test "user is valid with zero memberships" do
    user = build(:user)
    assert user.valid?
  end

  # === soft delete ===

  test "soft_delete! sets deleted_at and marks the user deleted without removing the row" do
    user = create(:user, company: @company)

    assert_no_difference("User.count") { user.soft_delete! }
    assert user.deleted?
    assert user.deleted_at.present?
    assert_not_nil User.find(user.id)
  end

  test "not_deleted and deleted scopes partition users by deleted_at" do
    kept = create(:user, company: @company)
    removed = create(:user, company: @company)
    removed.soft_delete!

    assert_includes User.not_deleted, kept
    assert_not_includes User.not_deleted, removed
    assert_includes User.deleted, removed
    assert_not_includes User.deleted, kept
  end

  test "restore! clears deleted_at" do
    user = create(:user, company: @company)
    user.soft_delete!

    user.restore!
    assert_not user.deleted?
    assert_nil user.deleted_at
  end

  test "restore! raises when the user is not deleted" do
    user = create(:user, company: @company)
    assert_raises(ActiveRecord::RecordNotFound) { user.restore! }
  end

  test "soft_delete! inside a transaction ends the sessions only once it commits" do
    user = create(:user)
    session = create(:user_session, user: user)

    User.transaction do
      user.soft_delete!
      assert_nil session.reload.revoked_at
    end

    assert user.reload.deleted?
    assert_not_nil session.reload.revoked_at
  end

  test "soft_delete! rolled back leaves the sessions alone" do
    user = create(:user)
    session = create(:user_session, user: user)

    User.transaction do
      user.soft_delete!
      raise ActiveRecord::Rollback
    end

    assert_not user.reload.deleted?
    assert_nil session.reload.revoked_at
  end

  test "soft_delete! preserves board activities authored by the user" do
    user = create(:user, company: @company)
    project = create(:project, company: @company, owner: user)
    board = create(:board, project: project)
    activity = BoardActivity.create!(
      board: board, event_type: :task_created, actor: user, actor_type: :human
    )

    assert_no_difference("BoardActivity.count") { user.soft_delete! }
    assert_equal user.id, activity.reload.actor_id
  end
end
