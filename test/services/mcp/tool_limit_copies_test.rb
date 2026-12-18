# frozen_string_literal: true

require "test_helper"

# A tool limit that a list save or a copy drops becomes a step that may call every
# tool (docs/design/mcp-step-tool-allowlist.md §4.1): every path that writes or copies
# a step's or a workflow's server list keeps the limits.
class MCP::ToolLimitCopiesTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @actor = Versions::Actor.ui(@user)
    @project = create(:project, company: @company, owner: @user)
    @tracker = create(:mcp_server, :custom, scope: @project, name: "tracker", transport: :http, url: "https://tracker.example.com/mcp")
    @docs = create(:mcp_server, :custom, scope: @project, name: "docs", transport: :http, url: "https://docs.example.com/mcp")
    @workflow = create(:workflow, scope: @project, name: "Triage",
                                  config: { "base_mcp_server_ids" => [ @tracker.id ],
                                            "base_mcp_tool_limits" => { @tracker.id => %w[search_issues get_issue] } })
    @step = create(:step, workflow: @workflow, name: "Read", position: 1, mcp_server_ids: [ @tracker.id, @docs.id ],
                          mcp_tool_limits: { @tracker.id => %w[search_issues] })
  end

  test "saving a server list keeps the limit of every server that stays on it" do
    @step.update!(mcp_server_ids: [ @docs.id, @tracker.id ])
    assert_equal({ @tracker.id => %w[search_issues] }, @step.reload.mcp_tool_limits)

    @workflow.merge_config!("base_mcp_server_ids" => [ @tracker.id, @docs.id ])
    assert_equal({ @tracker.id => %w[search_issues get_issue] }, @workflow.reload.base_mcp_tool_limits)

    @step.update!(mcp_server_ids: [ @docs.id ])
    @step.update!(mcp_server_ids: [ @docs.id, @tracker.id ])
    assert_equal({}, @step.reload.mcp_tool_limits, "a server taken off the list comes back without a limit")
  end

  test "a limit replaces every limit of the list, and has to name a server on it" do
    @step.update!(mcp_tool_limits: { @docs.id.to_s => %w[resolve] })
    assert_equal({ @docs.id => %w[resolve] }, @step.reload.mcp_tool_limits)

    other = create(:mcp_server, :custom, scope: @project, name: "other", transport: :http, url: "https://other.example.com/mcp")
    error = assert_raises(ActiveRecord::RecordInvalid) { @step.update!(mcp_tool_limits: { other.id => %w[x] }) }
    assert_match(/not on the list/, error.message)
  end

  test "a duplicate keeps the limits, in the same project and in another one" do
    copy = WorkflowDuplicator.new(@workflow, target_scope: @project).duplicate!
    assert_equal({ @tracker.id => %w[search_issues get_issue] }, copy.base_mcp_tool_limits)
    assert_equal({ @tracker.id => %w[search_issues] }, copy.steps.sole.mcp_tool_limits)

    elsewhere = create(:project, company: @company, owner: @user)
    copy = WorkflowDuplicator.new(@workflow, target_scope: elsewhere).duplicate!
    tracker_copy = MCPServer.find_by!(scope: elsewhere, name: "tracker")
    assert_equal({ tracker_copy.id => %w[search_issues get_issue] }, copy.base_mcp_tool_limits)
    assert_equal({ tracker_copy.id => %w[search_issues] }, copy.steps.sole.mcp_tool_limits)
  end

  test "a template export installs with the same limits" do
    result = Templates::Exporter.new(project: @project, namespace: "acme", slug: "triage", name: "Triage").call
    step_entry = result.package.definition["workflows"].sole["steps"].sole
    assert_equal({ "tracker" => %w[search_issues] }, step_entry["mcp_tool_limits"])

    template = CatalogTemplate.new.assign_package(result.package, commit_sha: SecureRandom.hex(20)).tap(&:save!)
    installed = Templates::Installer.new(catalog_template: template, user: @user, target: { company: @company },
                                         idempotency_key: "k1").apply.project
    workflow = installed.workflows.sole
    tracker = installed.mcp_servers.find_by!(name: "tracker")
    assert_equal({ tracker.id => %w[search_issues get_issue] }, workflow.base_mcp_tool_limits)
    assert_equal({ tracker.id => %w[search_issues] }, workflow.steps.sole.mcp_tool_limits)
  end

  test "a revert brings back the limits a version had, and none where it had none" do
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "v1") }
    v1 = @workflow.latest_version
    assert_equal({ @tracker.id.to_s => %w[search_issues] }, v1.snapshot["steps"].sole["mcp_tool_limits"])

    Versions.save!(@workflow, actor: @actor) do
      @step.update!(mcp_tool_limits: {})
      @workflow.merge_config!("base_mcp_tool_limits" => { @tracker.id => %w[get_issue] })
    end
    Versions.revert!(@workflow, to: v1, actor: @actor)

    assert_equal({ @tracker.id => %w[search_issues] }, @step.reload.mcp_tool_limits)
    assert_equal({ @tracker.id => %w[search_issues get_issue] }, @workflow.reload.base_mcp_tool_limits)
  end

  test "a draft carries the limits, and applying it clears one the draft removed" do
    draft = WorkflowDrafts.open!(@workflow, actor: @actor)
    draft_step = draft.steps.not_deleted.sole
    assert_equal({ @tracker.id => %w[search_issues] }, draft_step.mcp_tool_limits)
    assert_equal({ @tracker.id => %w[search_issues get_issue] }, draft.base_mcp_tool_limits)

    Versions.save!(draft, actor: @actor) do
      draft_step.update!(mcp_tool_limits: {})
      draft.merge_config!("base_mcp_tool_limits" => {})
    end
    WorkflowDrafts.apply!(draft, actor: @actor)

    assert_equal({}, @step.reload.mcp_tool_limits)
    assert_equal({}, @workflow.reload.base_mcp_tool_limits)
  end

  test "a builder save that sends no limits keeps them" do
    payload = { "name" => @workflow.name, "config" => { "base_mcp_server_ids" => [ @tracker.id ] },
                "steps" => [ { "id" => @step.id, "name" => "Read", "mcp_server_ids" => [ @tracker.id, @docs.id ] } ] }
    WorkflowAggregateSave.new(@workflow, payload).validate!.apply!
    assert_equal({ @tracker.id => %w[search_issues] }, @step.reload.mcp_tool_limits)
    assert_equal({ @tracker.id => %w[search_issues get_issue] }, @workflow.reload.base_mcp_tool_limits)

    payload["steps"].first["mcp_tool_limits"] = { @docs.id.to_s => %w[resolve] }
    WorkflowAggregateSave.new(@workflow, payload).validate!.apply!
    assert_equal({ @docs.id => %w[resolve] }, @step.reload.mcp_tool_limits)
  end
end
