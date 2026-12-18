# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::WorkflowRunsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @credential = create(:agent_credential, user: @user, company: @company)
    sign_in_as(@user)
  end

  test "index redirects into the unified sessions and runs list" do
    create_list(:workflow_run, 2, workflow: @workflow, project: @project, user: @user)

    get company_project_workflow_runs_path(@project)
    assert_redirected_to company_project_sessions_path(@project, type: "run")
  end

  test "show renders workflow run page" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)

    get company_project_workflow_run_path(@project, run)
    assert_inertia_page "Projects/WorkflowRuns/ShowPage"
  end

  test "status tells whether the run has ended" do
    running = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    completed = create(:workflow_run, :completed, workflow: @workflow, project: @project, user: @user)

    get status_company_project_workflow_run_path(@project, running)
    assert_response :success
    assert_equal({ "id" => running.id, "state" => "running", "finished" => false, "auth_pause" => nil }, response.parsed_body)

    get status_company_project_workflow_run_path(@project, completed)
    assert_equal({ "id" => completed.id, "state" => "completed", "finished" => true, "auth_pause" => nil }, response.parsed_body)
  end

  test "status names the agent whose login a paused run waits for" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    session = create(:terminal_session, :running, user: @user, project: @project, company: @company, state: "ready")
    create(:step_run, :running, workflow_run: run, terminal_session: session)
    session.merge_jsonb!(:metadata, "auth_paused_at" => Time.current.iso8601)
    run.pause!

    get status_company_project_workflow_run_path(@project, run)
    assert_equal({ "agent_type" => session.agent_type }, response.parsed_body["auth_pause"])
    assert_equal "paused", response.parsed_body["state"]
  end

  test "latest answers with the newest run of the card, or null before there is one" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))

    get latest_company_project_workflow_runs_path(@project, task_id: task.id)
    assert_response :success
    assert_nil response.parsed_body

    create(:workflow_run, :completed, workflow: @workflow, project: @project, user: @user, board_task: task)
    newest = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user, board_task: task)
    create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)

    get latest_company_project_workflow_runs_path(@project, task_id: task.id)
    assert_equal({ "id" => newest.id, "state" => "running", "finished" => false, "auth_pause" => nil }, response.parsed_body)
  end

  test "latest does not answer with a run of another project" do
    other_project = create(:project, company: @company, owner: @user)
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: task)

    get latest_company_project_workflow_runs_path(other_project, task_id: task.id)
    assert_nil response.parsed_body
  end

  test "status does not answer for a run of another project" do
    other_project = create(:project, company: @company, owner: @user)
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)

    get status_company_project_workflow_run_path(other_project, run)
    assert_response :not_found
  end

  test "create redirects on success" do
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    mock_workflow_execution_start

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: { workflow_id: @workflow.id, mode: "non_interactive" }
    }
    assert_redirected_to company_project_workflow_run_path(@project, WorkflowRun.sole)
    assert_equal "web", WorkflowRun.sole.source
  end

  test "cancel redirects" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    WorkflowService.stubs(:cancel)

    post cancel_company_project_workflow_run_path(@project, run)
    assert_response :redirect
  end

  test "approve_step redirects" do
    step = create(:step, workflow: @workflow, position: 1)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    create(:step_run, workflow_run: run, step: step, state: "running")
    WorkflowService.stubs(:approve_step)

    post approve_step_company_project_workflow_run_path(@project, run)
    assert_response :redirect
  end

  test "retry_step redirects" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    WorkflowService.stubs(:retry_step).returns(ok: true)

    post retry_step_company_project_workflow_run_path(@project, run)
    assert_response :redirect
  end

  test "retry_step flashes an alert when WorkflowService reports failure" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, :failed, workflow_run: run)
    WorkflowService.stubs(:retry_step).returns(ok: false, error: "Something went wrong.")

    post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: step_run.id }

    assert_response :redirect
    follow_redirect!
    assert_equal "Something went wrong.", flash[:alert]
  end

  test "retry_step on a failed run starts a new run and redirects to it" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, :failed, workflow_run: run)
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    assert_difference("WorkflowRun.count", 1) do
      post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: step_run.id }
    end

    new_run = WorkflowRun.order(:created_at).last
    assert_redirected_to company_project_workflow_run_path(@project, new_run)
    assert_not_equal run.id, new_run.id

    follow_redirect!
    assert_nil flash[:alert]
    # The old run is untouched.
    assert_equal "failed", run.reload.state
  end

  test "approve_step targets the given step_run_id when a run has more than one active step" do
    step_a = create(:step, workflow: @workflow, position: 1)
    step_b = create(:step, workflow: @workflow, position: 2)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    create(:step_run, workflow_run: run, step: step_a, state: "running")
    second_step_run = create(:step_run, workflow_run: run, step: step_b, state: "waiting_input")

    WorkflowService.expects(:approve_step).with(step_run: second_step_run, by: @user)

    post approve_step_company_project_workflow_run_path(@project, run), params: { step_run_id: second_step_run.id }
    assert_response :redirect
  end

  test "skip_step targets the given step_run_id when a run has more than one active step" do
    step_a = create(:step, workflow: @workflow, position: 1)
    step_b = create(:step, workflow: @workflow, position: 2)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    create(:step_run, workflow_run: run, step: step_a, state: "running")
    second_step_run = create(:step_run, workflow_run: run, step: step_b, state: "waiting_input")

    WorkflowService.expects(:skip_step).with(step_run: second_step_run, reason: "not needed", by: @user)

    post skip_step_company_project_workflow_run_path(@project, run),
         params: { step_run_id: second_step_run.id, reason: "not needed" }
    assert_response :redirect
  end

  test "retry_step 404s when step_run_id belongs to a different run" do
    other_run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    foreign_step_run = create(:step_run, :failed, workflow_run: other_run)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)

    post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: foreign_step_run.id }
    assert_response :not_found
  end

  test "skip_step redirects" do
    step = create(:step, workflow: @workflow, position: 1)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    create(:step_run, workflow_run: run, step: step, state: "running")
    WorkflowService.stubs(:skip_step)

    post skip_step_company_project_workflow_run_path(@project, run), params: { reason: "skip" }
    assert_response :redirect
  end

  test "viewer collaborator can read index but cannot create a run" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @company,
                                    email: "client@ext.com", password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(viewer)
    sign_in_as(viewer)

    get company_project_workflow_runs_path(@project)
    assert_redirected_to company_project_sessions_path(@project, type: "run")

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: { workflow_id: @workflow.id, mode: "non_interactive" }
    }
    assert_response :redirect
    assert_equal 0, WorkflowRun.where(project: @project).count
  end

  test "create without any agent credential starts nothing and says to connect an agent" do
    @credential.destroy!
    create(:step, workflow: @workflow, position: 1)

    post company_project_workflow_runs_path(@project), params: { workflow_run: { workflow_id: @workflow.id } }

    assert_redirected_to company_project_workflow_runs_path(@project)
    assert_equal "No agent credentials. Connect an agent in Profile settings to run workflows.", flash[:alert]
    assert_equal 0, WorkflowRun.count
  end

  test "create refuses a Custom run that switches on auto-run for a step requiring input" do
    step = create(:step, workflow: @workflow, position: 1, name: "Post to Slack", allow_non_interactive: false)

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: { workflow_id: @workflow.id, mode: "mixed", step_overrides: { step.id.to_s => { "autoRun" => true } } }
    }, as: :json

    assert_redirected_to company_project_workflow_runs_path(@project)
    assert_equal "Cannot run automatically: steps Post to Slack require user interaction", flash[:alert]
    assert_equal 0, WorkflowRun.count
  end

  test "create normalizes camelCase step_overrides keys to snake_case" do
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    mock_workflow_execution_start

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: {
        workflow_id: @workflow.id,
        mode: "mixed",
        step_overrides: { "1" => { "autoRun" => true } }
      }
    }, as: :json

    assert_response :redirect
    assert_equal({ "1" => { "auto_run" => true } }, WorkflowRun.last.step_overrides)
  end

  test "create passes through already snake_case step_overrides keys unchanged" do
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    mock_workflow_execution_start

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: {
        workflow_id: @workflow.id,
        mode: "mixed",
        step_overrides: { "1" => { "auto_run" => true } }
      }
    }, as: :json

    assert_response :redirect
    assert_equal({ "1" => { "auto_run" => true } }, WorkflowRun.last.step_overrides)
  end

  test "create keeps only auto_run in a step override and drops unknown value fields (F16)" do
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    mock_workflow_execution_start

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: {
        workflow_id: @workflow.id,
        mode: "mixed",
        step_overrides: { "1" => { "auto_run" => true, "requested_model" => "sneaky", "evil" => { "x" => 1 } } }
      }
    }, as: :json

    assert_response :redirect
    assert_equal({ "1" => { "auto_run" => true } }, WorkflowRun.last.step_overrides)
  end

  test "UC-2.7: where we host, the run page says why each queued session waits" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    with_company_limit(@company, 1)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: @project))
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    session = create(:terminal_session, user: @user, project: @project)
    create(:step_run, workflow_run: run, terminal_session: session)
    SessionAdmissionService.enqueue!(session)
    SessionAdmissionService.drain!

    get company_project_workflow_run_path(@project, run)

    assert_inertia_props do |props|
      assert_equal [ { "cause" => "company_full", "position" => 1, "workers" => 1, "projectMax" => 1, "sessionId" => session.id } ],
                   props[:admissionWaits]
    end
  end
end
