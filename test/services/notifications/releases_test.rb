# frozen_string_literal: true

require "test_helper"

class Notifications::ReleasesTest < ActiveSupport::TestCase
  CHANGELOG = Changelog.new(<<~MD)
    # Changelog

    ## [Unreleased]

    ## [1.2.0] - 2026-12-12

    ### Added
    - **Pages**: a page can be shared with the whole company. Shared pages are listed under **Pages**.
    - **Profile**: `list_runners` reads [runners](https://example.com/runners). `get_runner` reads one.
    - Operators: `NEW_VARIABLE` sets the limit.

    ### Fixed
    - **Admin**: the dashboard counts suspended companies.
    - **Inbox**: a step waiting for your decision no longer shows a stray dot.

    ## [1.1.0] - 2026-12-11

    ### Changed
    - **Tasks**: task budgets cap the time a task may spend.

    ## [1.0.1] - 2026-12-10

    ### Fixed
    - Runners: the relay restarts cleanly.
    - **Admin**: the members page lists owners first.

    ## [1.0.0] - 2026-12-09

    ### Added
    - **Workflows**: version history.
  MD

  setup do
    @company = create(:company)
    @reader = create(:user, company: @company)
  end

  test "the running release is announced once, to everyone in a workspace who has not turned it off" do
    opted_out = create(:user, company: @company)
    NotificationPreference.create!(user: opted_out, kind: "release.published", enabled: false)
    no_workspace = create(:user)
    suspended = create(:user, company: @company, membership_state: "suspended")
    in_two = create(:user, company: create(:company))
    create(:company_membership, user: in_two, company: @company)

    announcement = Notifications::Releases.announce!(version: "1.2.0", changelog: CHANGELOG)

    assert_equal [ "1.2.0" ], announcement.versions
    assert_equal 2, announcement.notified_count
    items = Notification.where(kind: "release.published")
    assert_equal [ @reader.id, in_two.id ].sort, items.pluck(:user_id).sort
    assert(items.all? { |item| item.company_id.nil? && item.subject == announcement })
    assert_equal({ "version" => "1.2.0", "versions" => [ "1.2.0" ] }, items.first.params)
    assert_not_includes items.pluck(:user_id), opted_out.id
    assert_not_includes items.pluck(:user_id), no_workspace.id
    assert_not_includes items.pluck(:user_id), suspended.id

    assert_no_difference -> { Notification.count } do
      assert_nil Notifications::Releases.announce!(version: "1.2.0", changelog: CHANGELOG)
    end
  end

  test "a later release covers the ones skipped since the last announcement; older and pre-releases are not announced" do
    ReleaseAnnouncement.create!(version: "1.0.0", versions: [ "1.0.0" ])

    announcement = Notifications::Releases.announce!(version: "1.2.0", changelog: CHANGELOG)

    assert_equal %w[1.2.0 1.1.0 1.0.1], announcement.versions
    item = Notification.find_by!(user: @reader, kind: "release.published")
    assert_equal [ "Includes 1.1.0 and 1.0.1" ], item.kind_definition.meta(item)
    assert_equal "/changelog#v1.2.0", item.kind_definition.target_path(item)

    %w[1.1.0 1.2.0 1.3.0-rc.1 ci unknown 0a1b2c3].each do |version|
      assert_nil Notifications::Releases.announce!(version: version, changelog: CHANGELOG), version
    end
  end

  test "a release with nothing people see is recorded and tells nobody" do
    announcement = Notifications::Releases.announce!(version: "1.0.1", changelog: CHANGELOG)

    assert_equal 0, announcement.notified_count
    assert_not Notification.exists?(kind: "release.published")
    assert_nil Notifications::Releases.announce!(version: "1.0.1", changelog: CHANGELOG)
  end

  test "highlights are the entries with a product area other than Admin, each cut to its first sentence" do
    assert_equal [
      { area: "Pages", text: "A page can be shared with the whole company." },
      { area: "Profile", text: "list_runners reads runners." },
      { area: "Inbox", text: "A step waiting for your decision no longer shows a stray dot." },
      { area: "Tasks", text: "Task budgets cap the time a task may spend." }
    ], Notifications::Releases.highlights(%w[1.2.0 1.1.0], changelog: CHANGELOG)
  end
end
