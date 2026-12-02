# frozen_string_literal: true

require "test_helper"

# The tracker_* tools work only with the trackers of the session's set
# (docs/design/session-trackers.md §6).
class InternalTools::TrackerSessionSetTest < ActiveSupport::TestCase
  setup do
    with_azure_devops_enabled
    @integration = create(:integration, :azure_devops, :active)
    @project = @integration.project
    @user = create(:user, company: @project.company)
    @boards = create(:project_tracker, :primary, integration: @integration, handle: "boards")
    @fakes = stub_azure_devops!(integration: @integration)
    @workflow = create(:workflow, scope: @project)
    @workflow_run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    @step_run = create(:step_run, workflow_run: @workflow_run, step: create(:step, workflow: @workflow))
    @session = create(:terminal_session, :running, :agent_session, user: @user, project: @project,
                                                                   mode: "non_interactive", initial_prompt: "work")
    @step_run.update!(terminal_session: @session)
    @session.reload
  end

  # A second Azure project on the same connection: the fakes answer for one integration.
  def second_tracker(**attributes)
    first = @integration.azure_project_ids.first
    extra = SecureRandom.uuid
    @integration.azure_devops_installation.update!(allowed_project_ids: [ first, extra ])
    @integration.update!(settings: @integration.settings.merge(
      "azure_project_ids" => [ first, extra ], "azure_project_names" => { first => "Customer Platform", extra => "Legacy" }
    ))
    create(:project_tracker, integration: @integration, external_scope_id: extra, name: "Legacy", handle: "legacy",
                             **attributes)
  end

  def run_tool(klass, **params)
    klass.new(params: params, session: @session.reload).execute
  end

  def tool_ok(result)
    assert_equal 0, result[:exit_code], result[:stderr]
    JSON.parse(result[:stdout])
  end

  def tool_error(result)
    assert_equal 1, result[:exit_code], result[:stdout]
    JSON.parse(result[:stderr])
  end

  test "tracker_list shows only the trackers of the set, and marks the default" do
    legacy = second_tracker
    attach_trackers(@session, @boards, legacy)

    rows = tool_ok(run_tool(InternalTools::TrackerList))["trackers"]

    assert_equal %w[boards legacy], rows.pluck("handle")
    assert_equal [ true, false ], rows.pluck("default")

    attach_trackers(@session, legacy)
    rows = tool_ok(run_tool(InternalTools::TrackerList))["trackers"]
    assert_equal [ "legacy" ], rows.pluck("handle")
    assert_equal [ true ], rows.pluck("default")
  end

  test "a handle outside the set is refused as not attached, and the error lists only the set" do
    legacy = second_tracker
    attach_trackers(@session, @boards)

    error = tool_error(run_tool(InternalTools::TrackerGetIssue, issue: "11", tracker: legacy.handle))

    assert_equal "tracker_not_attached", error["error"]
    assert_match(/not attached to this session/, error["message"])
    assert_equal [ "boards" ], error.dig("details", "trackers")
  end

  test "a handle that exists nowhere is refused the same way as one outside the set" do
    attach_trackers(@session, @boards)

    outside = tool_error(run_tool(InternalTools::TrackerGetIssue, issue: "11", tracker: "nope"))

    assert_equal "tracker_not_attached", outside["error"]
  end

  test "the primary is used only when it is in the set" do
    legacy = second_tracker
    other = second_tracker_named("other")
    attach_trackers(@session, legacy, other)

    error = tool_error(run_tool(InternalTools::TrackerGetIssue, issue: "11"))

    assert_equal "tracker_required", error["error"]
    assert_equal %w[legacy other], error.dig("details", "trackers")
  end

  test "the only tracker of the set is used, though the project's primary is another" do
    legacy = second_tracker
    attach_trackers(@session, legacy)

    assert_equal "legacy", tool_ok(run_tool(InternalTools::TrackerGetIssue, issue: "11"))["tracker"]
  end

  test "a primary that is not usable is skipped for the only usable tracker of the set" do
    legacy = second_tracker
    attach_trackers(@session, @boards, legacy)
    @boards.update_columns(status: "error")

    assert_equal "legacy", tool_ok(run_tool(InternalTools::TrackerGetIssue, issue: "11"))["tracker"]
    rows = tool_ok(run_tool(InternalTools::TrackerList))["trackers"]
    assert_equal [ false, true ], rows.pluck("default")
  end

  test "an empty set finds no tracker" do
    error = tool_error(run_tool(InternalTools::TrackerGetIssue, issue: "11"))

    assert_equal "no_tracker", error["error"]
    assert_match(/attached to this session/, error["message"])
    assert_empty tool_ok(run_tool(InternalTools::TrackerList))["trackers"]
  end

  test "the tracker a run started from is used, and stays used when another is the primary" do
    legacy = second_tracker
    attach_trackers(@session, @boards, legacy)
    @workflow_run.update!(shared_context: { "tracker" => { "project_tracker_id" => legacy.id } })

    assert_equal "legacy", tool_ok(run_tool(InternalTools::TrackerGetIssue, issue: "11"))["tracker"]
    rows = tool_ok(run_tool(InternalTools::TrackerList))["trackers"]
    assert_equal [ [ "boards", false, false ], [ "legacy", true, true ] ],
                 rows.map { |row| row.values_at("handle", "started_this_run", "default") }
  end

  test "a run started by a tracker that is no longer usable has no default, and an implicit call is refused" do
    legacy = second_tracker
    attach_trackers(@session, @boards, legacy)
    @workflow_run.update!(shared_context: { "tracker" => { "project_tracker_id" => legacy.id } })
    legacy.detach!

    rows = tool_ok(run_tool(InternalTools::TrackerList))["trackers"]

    assert_equal [ false, false ], rows.pluck("default")
    assert_equal "tracker_unavailable", tool_error(run_tool(InternalTools::TrackerGetIssue, issue: "11"))["error"]
  end

  test "a run started by a tracker outside the session's set has no default either" do
    legacy = second_tracker
    attach_trackers(@session, @boards)
    @workflow_run.update!(shared_context: { "tracker" => { "project_tracker_id" => legacy.id } })

    assert_equal [ false ], tool_ok(run_tool(InternalTools::TrackerList))["trackers"].pluck("default")
    assert_equal "tracker_unavailable", tool_error(run_tool(InternalTools::TrackerGetIssue, issue: "11"))["error"]
  end

  test "a detached tracker in the set is not usable" do
    legacy = second_tracker
    attach_trackers(@session, @boards, legacy)
    legacy.detach!

    error = tool_error(run_tool(InternalTools::TrackerGetIssue, issue: "11", tracker: "legacy"))

    assert_equal "tracker_unavailable", error["error"]
  end

  test "a read-only tracker in the set reads, refuses writes, and the hint names the primary only if it is in the set" do
    legacy = second_tracker(access: "read_only")
    attach_trackers(@session, @boards, legacy)

    assert_equal "legacy", tool_ok(run_tool(InternalTools::TrackerGetIssue, issue: "11", tracker: "legacy"))["tracker"]
    error = tool_error(run_tool(InternalTools::TrackerAddComment, tracker: "legacy", issue: "11", body: "x"))
    assert_equal "read_only", error["error"]
    assert_match(/primary tracker is 'boards'/, error["message"])

    attach_trackers(@session, legacy)
    error = tool_error(run_tool(InternalTools::TrackerAddComment, tracker: "legacy", issue: "11", body: "x"))
    assert_equal "read_only", error["error"]
    assert_no_match(/boards/, error["message"])
    assert_empty @fakes.work_items.calls_to(:add_comment)
  end

  test "a read-only tracker can be the only one of a set" do
    only = second_tracker(access: "read_only")
    attach_trackers(@session, only)

    assert_equal "read_only", tool_error(run_tool(InternalTools::TrackerAddComment, issue: "11", body: "x"))["error"]
  end

  def second_tracker_named(handle)
    extra = SecureRandom.uuid
    ids = @integration.azure_project_ids + [ extra ]
    @integration.azure_devops_installation.update!(allowed_project_ids: ids)
    @integration.update!(settings: @integration.settings.merge("azure_project_ids" => ids))
    create(:project_tracker, integration: @integration, external_scope_id: extra, name: handle.capitalize, handle: handle)
  end
end
