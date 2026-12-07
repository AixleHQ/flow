# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::SessionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    sign_in_as(@user)
  end

  test "index renders the unified sessions and runs page" do
    get company_project_sessions_path(@project)
    assert_inertia_page "Projects/Sessions/SessionsRunsPage"
  end

  test "index sorts and narrows the feed through q and the workflow filter" do
    workflow = create(:workflow, scope: @project, name: "Weekly GA report")
    create(:terminal_session, :agent_session, user: @user, project: @project)
    older = create(:workflow_run, workflow: workflow, project: @project, user: @user, created_at: 2.hours.ago)
    newer = create(:workflow_run, workflow: workflow, project: @project, user: @user, created_at: 1.hour.ago)

    get company_project_sessions_path(@project, workflow_id: workflow.id, q: { s: "created_at asc" })

    assert_equal [ older.id, newer.id ], inertia.props[:entries].map { |e| e[:id] }
    assert_equal "created_at asc", inertia.props[:query][:s]
    assert_equal workflow.id.to_s, inertia.props[:filters][:workflowId]
    assert_equal [ { id: workflow.id, name: "Weekly GA report" } ], inertia.props[:workflowOptions].map(&:symbolize_keys)
  end

  test "a run started for a board task names it in its row, on the page and on a live refresh" do
    workflow = create(:workflow, scope: @project)
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    tasks = Array.new(2) { |i| create(:board_task, board: board, board_column: column, title: "Fix login #{i}") }
    runs = tasks.map { |task| create(:workflow_run, workflow: workflow, project: @project, user: @user, board_task: task) }
    loose = create(:workflow_run, workflow: workflow, project: @project, user: @user)

    queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries << payload[:sql] }
    begin
      get company_project_sessions_path(@project)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    rows = inertia.props[:entries].index_by { |e| e[:id] }
    tasks.zip(runs).each do |task, run|
      assert_equal({ "number" => task.number, "title" => task.title }, rows.fetch(run.id)[:task].stringify_keys)
    end
    assert_nil rows.fetch(loose.id)[:task]
    per_row = queries.grep(/FROM "board_tasks" WHERE "board_tasks"\."id" = /)
    assert_empty per_row, per_row.inspect

    get rows_company_project_sessions_path(@project, run_ids: [ runs.first.id ])

    assert_equal({ "number" => tasks.first.number, "title" => "Fix login 0" }, response.parsed_body["entries"].first["task"])

    get company_project_sessions_path(@project, task_number: tasks.last.number)

    assert_equal [ runs.last.id ], inertia.props[:entries].map { |e| e[:id] }
    assert_equal tasks.last.number.to_s, inertia.props[:filters][:taskNumber]
    assert_equal tasks.map(&:number).sort.reverse, inertia.props[:taskOptions].map { |t| t.symbolize_keys[:number] }
  end

  test "new renders new session page" do
    get new_company_project_session_path(@project)
    assert_inertia_page "Projects/Sessions/NewPage"
  end

  test "the session form offers the project's live pages once interactive pages are on" do
    live = create(:page, project: @project, title: "Launch plan")
    create(:page, :off, project: @project)

    get new_company_project_session_path(@project)
    assert_empty inertia.props[:pages]

    @company.update!(interactive_pages_enabled: true)
    @project.update!(interactive_pages_enabled: true)
    get new_company_project_session_path(@project)
    assert_equal [ { id: live.id, name: "Launch plan" } ], inertia.props[:pages].map(&:symbolize_keys)
  end

  test "show renders session page" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project)

    get company_project_session_path(@project, session)
    assert_inertia_page "Projects/Sessions/ShowPage"
  end

  test "the run drawer lists workflow steps without counting runs per workflow" do
    workflows = Array.new(3) do |index|
      workflow = create(:workflow, name: "Flow #{index}", scope: @project)
      create(:step, workflow: workflow, name: "Draft #{workflow.name}")
      workflow
    end

    queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      queries << payload[:sql]
    end

    begin
      get company_project_sessions_path(@project), headers: {
        "X-Inertia" => "true",
        "X-Inertia-Partial-Component" => "Projects/Sessions/SessionsRunsPage",
        "X-Inertia-Partial-Data" => "create_options"
      }
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_response :success
    per_workflow = queries.grep(/FROM "workflow_runs" WHERE "workflow_runs"\."workflow_id" =/)
    assert_empty per_workflow, per_workflow.inspect

    listed = response.parsed_body.dig("props", "createOptions", "workflows").index_by { |workflow| workflow["name"] }
    workflows.each do |workflow|
      steps = listed.fetch(workflow.name).fetch("steps")
      assert_equal [ "Draft #{workflow.name}" ], steps.map { |step| step["name"] }
      assert_not listed[workflow.name].key?("runsCount")
    end
  end

  # == waiting for a worker (docs/design/worker-priorities.md §6.5) ==

  test "UC-2.4: where we host, a queued session's page says why it waits and where it stands" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    with_company_limit(@company, 1)
    2.times { SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: @project)) }
    SessionAdmissionService.drain!
    queued = SessionAdmission.queued.sole.terminal_session

    get company_project_session_path(@project, queued)

    assert_inertia_props do |props|
      assert_equal({ "cause" => "company_full", "position" => 1, "workers" => 1, "projectMax" => 1 }, props[:admissionWait])
      assert_nil props[:addWorkers], "a wait under 5 minutes suggests nothing"
    end
  end

  test "UC-5.1: a session that has waited 5 minutes for the company's workers suggests adding one" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    with_company_limit(@company, 1)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: @project))
    SessionAdmissionService.drain!
    queued = travel_to(6.minutes.ago) do
      SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: @project)).terminal_session
    end

    get company_project_session_path(@project, queued)

    assert_inertia_props { |props| assert_equal "card", props[:addWorkers]["kind"] }
  end
end
