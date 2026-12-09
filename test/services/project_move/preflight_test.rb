# frozen_string_literal: true

require "test_helper"

class ProjectMove::PreflightTest < ActiveSupport::TestCase
  setup do
    @s = ProjectMoveScenario.new.build
  end

  test "reports what the move will do without doing any of it" do
    preflight = ProjectMove::Preflight.new(project: @s.project, target: @s.target)

    assert preflight.movable?, preflight.blockers.to_sentence
    assert_equal [ @s.outsider ], preflight.missing_members
    assert_equal [ @s.company_asset ], preflight.company_assets
    assert_equal [ @s.company_repository ], preflight.detached_repositories
    assert_equal [ @s.pending_run ], preflight.runs_to_cancel
    assert_equal [ @s.chat_binding ], preflight.chat_bindings
    assert_equal [ "Launchpad (2)", "launchpad-2" ], [ preflight.name_after, preflight.slug_after ]
    assert preflight.reservation_dropped?
    assert_equal [ @s.owner, @s.shared_member, @s.target_admin ].sort_by(&:name), preflight.owner_candidates.to_a

    assert_equal @s.source, @s.project.reload.company
    assert_equal "pending", @s.pending_run.reload.state
  end

  test "the project's own company and an inactive company each block the move" do
    @s.target.suspend!

    blockers = ProjectMove::Preflight.new(project: @s.project, target: @s.target).blockers
    own = ProjectMove::Preflight.new(project: @s.project, target: @s.source).blockers

    assert_equal [ "Contoso is suspended and cannot take projects." ], blockers
    assert_includes own, "The project already belongs to Northwind."
  end

  test "a live agent does not block the move; its session is listed to cancel, with whose it is" do
    live = create(:terminal_session, :agent_session, project: @s.project, user: @s.owner, state: "running")

    preflight = ProjectMove::Preflight.new(project: @s.project, target: @s.target)

    assert preflight.movable?, preflight.blockers.to_sentence
    assert_equal [ live ], preflight.sessions_to_cancel
    assert_equal [ { "id" => live.id, "state" => "running", "type" => "agent_session", "user" => @s.owner.name } ],
                 preflight.to_h["cancelled_sessions"]
  end

  test "a run's own step session is cancelled with its run, not listed on its own" do
    run = create(:workflow_run, :running, workflow: @s.workflow, project: @s.project, user: @s.owner)
    step_session = create(:terminal_session, project: @s.project, user: @s.owner, state: "running")
    create(:step_run, :running, workflow_run: run, step: @s.step, terminal_session: step_session)

    preflight = ProjectMove::Preflight.new(project: @s.project, target: @s.target)

    assert_equal [ @s.pending_run, run ], preflight.runs_to_cancel
    assert_empty preflight.sessions_to_cancel
  end

  test "a queued session no run accounts for is cancelled on its own" do
    queued = create(:terminal_session, :agent_session, project: @s.project, user: @s.owner, state: "queued")

    preflight = ProjectMove::Preflight.new(project: @s.project, target: @s.target)

    assert_equal [ queued ], preflight.sessions_to_cancel
    assert preflight.movable?
  end

  test "names the people who have no agent credential in the target" do
    create(:agent_credential, user: @s.shared_member, company: @s.target)

    preflight = ProjectMove::Preflight.new(project: @s.project, target: @s.target)

    assert_not_includes preflight.people_without_agent_credentials, @s.shared_member
    assert_includes preflight.people_without_agent_credentials, @s.owner
  end

  test "counts each person's assigned tasks and names their teams, and the teams their leaving empties" do
    crew = create(:project_team, project: @s.project, name: "Release crew")
    create(:project_team_member, project_team: crew, user: @s.outsider)
    mixed = create(:project_team, project: @s.project, name: "Mixed")
    create(:project_team_member, project_team: mixed, user: @s.outsider)
    create(:project_team_member, project_team: mixed, user: @s.shared_member)
    @s.schedule_binding.update!(run_as_team: crew)

    preflight = ProjectMove::Preflight.new(project: @s.project, target: @s.target)

    assert_equal({ @s.outsider.id => 1, @s.shared_member.id => 1 }, preflight.assignment_counts)
    assert_equal [ crew, mixed ], preflight.teams_by_member[@s.outsider.id]
    assert_equal [ crew ], preflight.teams_emptied_by([ @s.outsider.id ])
    assert_equal({ "id" => crew.id, "name" => "Release crew", "triggers" => 1, "tasks" => 0 }, preflight.team_row(crew))
  end

  test "lists where each detached integration is attached, and which ones a Slack of the target takes over" do
    shared = slack_install(@s.source, "T0SHARED")
    other = slack_install(@s.source, "T0OTHER")
    successor = slack_install(@s.target, "T0SHARED")
    @s.workflow.merge_config!("base_integration_ids" => [ shared.id ])
    @s.step.update!(integration_ids: [ shared.id, other.id ])

    rows = ProjectMove::Preflight.new(project: @s.project, target: @s.target).to_h["detached_integrations"]

    assert_equal [
      { "id" => shared.id, "name" => shared.name, "provider" => "slack", "attached_to" => [ "Release", "Release › Draft" ],
        "switched_to" => { "id" => successor.id, "name" => successor.name } },
      { "id" => other.id, "name" => other.name, "provider" => "slack", "attached_to" => [ "Release › Draft" ] }
    ], rows.sort_by { |row| row["id"] }
  end

  private

  def slack_install(company, team_id)
    create(:integration, provider: :slack, status: :active, company: company, name: "#{company.name} #{team_id}",
                         settings: { "team_id" => team_id, "team_name" => team_id })
  end
end

class ProjectMove::PreflightRunnersTest < ActiveSupport::TestCase
  setup do
    @s = ProjectMoveScenario.new.build
    @runner = create(:runner, company: @s.source, name: "Prod VPC")
  end

  def blockers = ProjectMove::Preflight.new(project: @s.project, target: @s.target).blockers

  test "workflows that name a runner do not block; the report lists them as switching to Hosted, archived ones included" do
    @s.workflow.update!(runner: @runner)
    archived = create(:workflow, scope: @s.project, name: "Hotfix", runner: @runner, deleted_at: Time.current)

    preflight = ProjectMove::Preflight.new(project: @s.project, target: @s.target)

    assert preflight.movable?, preflight.blockers.to_sentence
    assert_equal [ { "id" => archived.id, "name" => "Hotfix", "archived" => true, "runner" => "Prod VPC" },
                   { "id" => @s.workflow.id, "name" => "Release", "archived" => false, "runner" => "Prod VPC" } ],
                 preflight.to_h["workflows_switched_to_hosted"]
  end

  test "a runner the project owns blocks the move, a deleted one included" do
    create(:runner, company: @s.source, project: @s.project, name: "Lab", deleted_at: Time.current)

    assert_includes blockers, "Runner Lab (deleted) belongs to this project, and a runner cannot move to another company."
  end

  test "past runs and sessions on a runner do not block; the report counts what the move clears" do
    create(:workflow_run, :completed, workflow: @s.workflow, project: @s.project, user: @s.owner, runner: @runner)
    create(:terminal_session, :agent_session, project: @s.project, user: @s.owner, state: "failed", runner: @runner)

    preflight = ProjectMove::Preflight.new(project: @s.project, target: @s.target)

    assert preflight.movable?, preflight.blockers.to_sentence
    assert_equal({ "runs" => 1, "sessions" => 1 }, preflight.to_h["cleared_runner_references"])
  end

  test "a GitHub installation the source still holds elsewhere is switched off, and the target cannot take it" do
    connection = github_app_connection("4242", company: @s.source, project: @s.project)
    github_app_connection("4242", company: @s.source)

    reason = ProjectMove::Preflight.new(project: @s.project, target: @s.target).deactivated_integrations.to_h[connection]

    assert_includes reason, "#{@s.target.name} cannot connect it again while #{@s.source.name} keeps it."
  end

  test "with installation owners verified, a GitHub installation can serve both companies and stays connected" do
    connection = github_app_connection("4242", company: @s.source, project: @s.project)
    github_app_connection("4242", company: @s.source)
    Github::InstallationOwnership.stubs(:enforced?).returns(true)

    preflight = ProjectMove::Preflight.new(project: @s.project, target: @s.target)

    assert_not_includes preflight.deactivated_integrations.to_h, connection
  end

  private

  def github_app_connection(installation_id, **attributes)
    integration = build(:integration, :github, :active, **attributes)
    integration.credentials_data = { installation_id: installation_id }
    integration.tap(&:save!)
  end
end
