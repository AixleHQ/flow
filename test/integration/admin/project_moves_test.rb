# frozen_string_literal: true

require "test_helper"

class Admin::ProjectMovesTest < ActionDispatch::IntegrationTest
  setup do
    @s = ProjectMoveScenario.new.build
    @admin = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
  end

  test "only a super admin reaches the move" do
    sign_in_as(@s.owner)

    get new_admin_project_move_path(@s.project)
    assert_redirected_to admin_login_path

    post admin_project_move_path(@s.project), params: move_params
    assert_redirected_to admin_login_path
    assert_equal @s.source, @s.project.reload.company
  end

  test "the preflight lists what the move will do" do
    sign_in_as(@admin)

    get new_admin_project_move_path(@s.project, target_company_id: @s.target.id)

    assert_response :success
    body = response.body
    assert_includes body, "Launchpad (2)"
    assert_includes body, "handbook/style.md"
    assert_includes body, "northwind/site"
    assert_includes body, "Run ##{@s.pending_run.id}"
    assert_includes body, @s.outsider.email
    assert_includes body, "Ask in Slack"
    assert_includes body, "reserved 2 concurrent sessions"
  end

  test "a live agent is offered for cancelling, and the move can be confirmed" do
    live = create(:terminal_session, :agent_session, project: @s.project, user: @s.owner, state: "running")
    sign_in_as(@admin)

    get new_admin_project_move_path(@s.project, target_company_id: @s.target.id)

    assert_response :success
    page = Nokogiri::HTML(response.body)
    assert_includes page.text.squish, "Session ##{live.id} — Agent session, #{@s.owner.name} (running)"
    assert page.at_css("input[type=checkbox][name=confirm_cancellations]"), "the cancellation can be confirmed"
    assert_not page.at_css("input[type=submit][value='Move project']")["disabled"]
  end

  test "a blocked move says why beside the button, with nothing to confirm" do
    create(:runner, company: @s.source, project: @s.project, name: "Lab")
    sign_in_as(@admin)

    get new_admin_project_move_path(@s.project, target_company_id: @s.target.id)

    page = Nokogiri::HTML(response.body)
    actions = page.at_css(".move-actions:has(input[value='Move project'])")
    assert actions.at_css("input[type=submit]")["disabled"]
    assert_includes actions.text.squish, "Runner Lab belongs to this project"
    assert_nil actions.at_css("input[name=confirm_cancellations]"), "there is a run to cancel, but the move is blocked"
  end

  test "the preflight and the report list the workflows that switch to Hosted" do
    runner = create(:runner, company: @s.source, name: "Prod VPC")
    @s.workflow.update!(runner: runner)
    create(:workflow, scope: @s.project, name: "Hotfix", runner: runner, deleted_at: Time.current)
    sign_in_as(@admin)

    get new_admin_project_move_path(@s.project, target_company_id: @s.target.id)

    assert_response :success
    assert_includes response.body, "Workflows to switch to Hosted"
    assert_includes response.body, "Hotfix (archived) — was on runner Prod VPC"
    assert_includes response.body, "Release — was on runner Prod VPC"

    post admin_project_move_path(@s.project), params: move_params
    follow_redirect!

    assert_includes response.body, "Workflows switched to Hosted"
    assert_nil @s.workflow.reload.runner_id
  end

  test "the preflight and the report say what taking people off costs and where an integration goes missing" do
    crew = create(:project_team, project: @s.project, name: "Release crew")
    create(:project_team_member, project_team: crew, user: @s.outsider)
    @s.schedule_binding.update!(run_as_team: crew)
    slack = create(:integration, provider: :slack, status: :active, company: @s.source, name: "Northwind Slack",
                                 settings: { "team_id" => "T0NORTH", "team_name" => "Northwind" })
    @s.step.update!(integration_ids: [ slack.id ])
    sign_in_as(@admin)

    get new_admin_project_move_path(@s.project, target_company_id: @s.target.id)

    assert_response :success
    body = response.body.squish
    assert_includes body, "1 assigned task, in team Release crew"
    assert_includes body, "Take them off the project and clear their 1 task assignment"
    assert_includes body, "leaves no one in team Release crew (1 trigger, 0 assigned tasks)"
    assert_includes body, "Integrations to detach from workflows"
    assert_includes body, "<li>Release › Draft</li>"

    post admin_project_move_path(@s.project), params: move_params(member_policy: "drop")
    follow_redirect!

    body = response.body.squish
    assert_includes body, "Teams left with no one"
    assert_includes body, "Release crew — 1 trigger, 0 assigned tasks"
    assert_includes body, "Integrations detached from workflows"
  end

  test "moving shows the report and leaves it on the project" do
    sign_in_as(@admin)

    post admin_project_move_path(@s.project), params: move_params

    assert_redirected_to admin_project_move_path(@s.project)
    assert_equal @s.target, @s.project.reload.company
    follow_redirect!
    assert_response :success
    assert_includes response.body, "Moved from <strong>Northwind</strong> to\n    <strong>Contoso</strong>"
    assert_includes response.body, @s.outsider.email

    get admin_project_path(@s.project)
    assert_includes response.body, "Last move"
  end

  test "a refused move goes back to the preflight with the reason" do
    sign_in_as(@admin)

    post admin_project_move_path(@s.project), params: move_params(member_policy: "block")

    assert_redirected_to new_admin_project_move_path(@s.project, target_company_id: @s.target.id)
    follow_redirect!
    assert_includes response.body, "is not a member of Contoso"
    assert_equal @s.source, @s.project.reload.company
  end

  test "the project edit form no longer changes the company" do
    sign_in_as(@admin)

    patch admin_project_path(@s.project), params: { project: { company_id: @s.target.id, name: "Renamed" } }

    project = @s.project.reload
    assert_equal [ @s.source, "Renamed" ], [ project.company, project.name ]
  end

  private

  def move_params(member_policy: "add")
    { target_company_id: @s.target.id, owner_id: @s.owner.id, member_policy: member_policy, confirm_cancellations: "1" }
  end
end
