# frozen_string_literal: true

require "test_helper"

class Notifications::PreferencesTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user, name: "Web")
  end

  def row(payload, key)
    payload[:categories].flat_map { |category| category[:rows] }.find { |row| row[:key] == key }
  end

  test "lists each setting once, its variants as the kinds behind it, admin rows to admins only" do
    payload = Notifications::Preferences.payload(@user)

    assert_equal [ "needs_action", "runs", "tasks", "personal", "product" ], payload[:categories].pluck(:key)
    failed = row(payload, "run.failed")
    assert_equal [ [ "run.failed.mine", true ], [ "run.failed.trigger", true ] ],
                 failed[:variants].map { |variant| [ variant[:key], variant[:enabled] ] }
    assert_equal [ false ], row(payload, "run.finished")[:variants].select { |v| v[:key] == "run.finished.trigger" }.pluck(:enabled)
    assert row(payload, "step.awaiting_decision")[:passes_mute]
    assert_nil row(payload, "membership.join_requested")

    @user.company_memberships.update_all(role: "admin")
    assert row(Notifications::Preferences.payload(@user), "membership.join_requested")[:admins_only]
  end

  test "stores only what differs from the default, and reset returns to the defaults" do
    Notifications::Preferences.update(@user, "run.failed.mine" => false, "run.finished.trigger" => "true",
                                             "task.assigned" => true)

    assert_equal({ "run.failed.mine" => false, "run.finished.trigger" => true },
                 NotificationPreference.where(user: @user).pluck(:kind, :enabled).to_h)

    Notifications::Preferences.update(@user, "run.failed.mine" => true)
    assert_equal [ "run.finished.trigger" ], NotificationPreference.where(user: @user).pluck(:kind)
    assert Notifications::Preferences.payload(@user)[:customized]

    Notifications::Preferences.reset(@user)
    assert_empty NotificationPreference.where(user: @user)
  end

  test "an unknown kind is refused" do
    assert_raises(Notifications::Registry::UnknownKind) { Notifications::Preferences.update(@user, "nope" => true) }
  end

  test "muting moves a project from the projects to mute to the muted ones, once" do
    2.times { Notifications::Preferences.mute(@user, @project) }

    payload = Notifications::Preferences.payload(@user)
    assert_equal [ { id: @project.id, name: "Web", company_name: @company.name } ], payload[:muted_projects]
    assert_not_includes payload[:mutable_projects].pluck(:id), @project.id

    Notifications::Preferences.unmute(@user, @project.id)
    assert_empty Notifications::Preferences.payload(@user)[:muted_projects]
  end
end
