# frozen_string_literal: true

require "test_helper"

class ContextBuilders::AvailableTrackersTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @session = create(:terminal_session, :agent_session, user: @user, project: @project, mode: "interactive")
  end

  def create_tracker(**attributes)
    integration = create(:integration, :azure_devops, :active, company: @company, project: @project)
    create(:project_tracker, integration: integration, project: @project, **attributes)
  end

  test "not applicable to a session with no trackers and no tracker tool" do
    assert_not ContextBuilders::AvailableTrackers.new(@session).applicable?
  end

  test "lists the session's trackers by handle, provider, project and access, and marks the default" do
    boards = create_tracker(primary: true, handle: "boards")
    legacy = create_tracker(handle: "legacy", access: "read_only")
    @session.trackers << boards << legacy

    builder = ContextBuilders::AvailableTrackers.new(@session.reload)
    section = builder.build.first

    assert builder.applicable?
    assert_equal "available-trackers", section.tag
    assert_includes section.content, "| Handle | Provider | Project | Access | Default |"
    assert_includes section.content, "| boards | azure_devops | #{boards.external_scope_id} | read_write | yes |"
    assert_includes section.content, "| legacy | azure_devops | #{legacy.external_scope_id} | read_only |  |"
    assert_includes section.content, "Pass the **handle** as `tracker`"
  end

  test "a tracker of the project that is not in the set is not listed" do
    create_tracker(handle: "elsewhere")
    mine = create_tracker(handle: "mine")
    @session.trackers << mine

    content = ContextBuilders::AvailableTrackers.new(@session.reload).build.first.content

    assert_includes content, "| mine |"
    assert_not_includes content, "elsewhere"
  end

  test "says so when tracker tools are attached and the set is empty" do
    @session.tools << Tool.shadow_for(Tools::Registry.fetch("tracker_get_issue"))

    builder = ContextBuilders::AvailableTrackers.new(@session.reload)

    assert builder.applicable?
    assert_includes builder.build.first.content, "No tracker is attached to this session"
  end

  test "tracker tools the config gained after the session started do not produce the empty-set section" do
    resolver = ->(*) { raise "the builder must not resolve the session config" }

    SessionConfigResolver.stub(:resolve, resolver) do
      builder = ContextBuilders::AvailableTrackers.new(@session.reload)

      assert_not builder.applicable?
    end
  end

  test "never prints credentials or URLs" do
    tracker = create_tracker(handle: "boards")
    @session.trackers << tracker

    content = ContextBuilders::AvailableTrackers.new(@session.reload).build.first.content

    assert_not_includes content, "https://"
  end
end
