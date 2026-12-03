# frozen_string_literal: true

require "test_helper"

# Trackers attached to workflows, steps and sessions (docs/design/session-trackers.md §4).
class SessionTrackersTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @step = create(:step, workflow: @workflow)
    @tracker = create_tracker(@project, primary: true)
  end

  def foreign_project
    other = create(:company)
    create(:project, company: other, owner: create(:user, company: other))
  end

  def create_tracker(project, **attributes)
    integration = create(:integration, :azure_devops, :active, company: project.company, project: project)
    create(:project_tracker, integration: integration, project: project, **attributes)
  end

  test "a workflow and a step keep their tracker lists as resource links" do
    @workflow.merge_config!("base_tracker_ids" => [ @tracker.id ])
    @step.update!(tracker_ids: [ @tracker.id ])

    assert_equal [ @tracker.id ], @workflow.reload.base_tracker_ids
    assert_equal [ @tracker.id ], @step.reload.tracker_ids
    assert_equal [ @tracker.id ], @workflow.linked_config["base_tracker_ids"]
  end

  test "a tracker of another project or another company is refused on a workflow and a step" do
    sibling = create_tracker(create(:project, company: @company, owner: @user))
    elsewhere = create_tracker(foreign_project)

    [ sibling, elsewhere ].each do |tracker|
      assert_raises(ActiveRecord::RecordInvalid) { @workflow.merge_config!("base_tracker_ids" => [ tracker.id ]) }
      assert_raises(ActiveRecord::RecordInvalid) { @step.update!(tracker_ids: [ tracker.id ]) }
    end
  end

  test "an unknown tracker id is refused, never dropped" do
    assert_raises(ActiveRecord::RecordInvalid) { @workflow.merge_config!("base_tracker_ids" => [ 999_999_999 ]) }
    assert_raises(ActiveRecord::RecordInvalid) { @step.update!(tracker_ids: [ 999_999_999 ]) }
  end

  test "a detached tracker is refused on a new attachment, and stays on a list that already holds it" do
    @step.update!(tracker_ids: [ @tracker.id ])
    @tracker.detach!
    other = create_tracker(@project, name: "Legacy")
    other.detach!

    assert_raises(ActiveRecord::RecordInvalid) { @step.update!(tracker_ids: [ other.id ]) }
    assert_equal [ @tracker.id ], @step.reload.tracker_ids
    assert @step.update(name: "Renamed")
  end

  test "a system workflow holds no trackers" do
    system = create(:workflow, :system)

    assert_raises(ActiveRecord::RecordInvalid) { system.merge_config!("base_tracker_ids" => [ @tracker.id ]) }
  end

  test "deleting a tracker drops its links and its session rows" do
    @step.update!(tracker_ids: [ @tracker.id ])
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    session.trackers << @tracker

    @tracker.destroy!

    assert_empty @step.reload.tracker_ids
    assert_empty session.reload.trackers
  end

  test "detaching a tracker keeps its links" do
    @step.update!(tracker_ids: [ @tracker.id ])

    @tracker.detach!

    assert_equal [ @tracker.id ], @step.reload.tracker_ids
  end

  test "a session is created with the trackers it names, and refuses a foreign or a detached one" do
    session = build(:terminal_session, :agent_session, user: @user, project: @project)
    session.trackers = [ @tracker ]
    assert session.valid?

    session.trackers = [ create_tracker(foreign_project) ]
    assert_not session.valid?

    detached = create_tracker(@project)
    detached.detach!
    session.trackers = [ detached ]
    assert_not session.valid?
    assert_match(/detached/, session.errors[:trackers].join)
  end

  test "a session without a project has no tracker to name" do
    session = build(:terminal_session, :agent_session, user: @user, project: nil, company: @company)
    session.trackers = [ @tracker ]

    assert_not session.valid?
  end
end
