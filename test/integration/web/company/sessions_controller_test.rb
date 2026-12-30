# frozen_string_literal: true

require "test_helper"

class Web::Company::SessionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :owner, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(@user)
  end

  test "UC-5.1: a queued session's page suggests adding workers once it has waited 5 minutes for them" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    project = create(:project, company: @company, owner: @user)
    with_company_limit(@company, 1)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: project))
    SessionAdmissionService.drain!
    queued = travel_to(6.minutes.ago) do
      SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: project)).terminal_session
    end

    get company_session_path(queued)

    assert_inertia_props do |props|
      assert_equal "company_full", props[:admissionWait]["cause"]
      assert_equal "card", props[:addWorkers]["kind"]
    end
  end

  test "a session of a project hidden from the viewer is neither listed nor opened" do
    colleague = create(:user, :employee, :onboarding_completed, company: @company, share_active_sessions: true)
    sandbox = create(:project, company: @company, owner: colleague, visibility: "private")
    open_project = create(:project, company: @company, owner: colleague)
    hidden = create(:terminal_session, :agent_session, user: colleague, project: sandbox, state: "running")
    shown = create(:terminal_session, :agent_session, user: colleague, project: open_project, state: "running")

    get company_sessions_path

    assert_equal [ shown.id ], inertia.props[:sessions].map { |row| row[:id] }
    assert_not_includes inertia.props[:projectOptions].pluck(:id), sandbox.id

    get company_session_path(hidden)
    assert_response :not_found
  end

  test "index renders sessions page" do
    get company_sessions_path
    assert_inertia_page "Company/Sessions/Index"
  end

  test "index lists colleagues' running interactive steps without N+1 queries" do
    colleague = create(:user, :employee, :onboarding_completed, company: @company)
    project = create(:project, company: @company, owner: @user)
    2.times do
      run = create(:workflow_run, project: project, user: colleague)
      create(:step_run, workflow_run: run, state: "running",
                        terminal_session: create(:terminal_session, :running, user: colleague, project: project,
                                                                              session_type: "workflow_step", mode: "interactive"))
    end

    get company_sessions_path

    assert_response :success
    assert_equal [ true, true ], inertia.props[:sessions].pluck(:suspendable)
  end

  test "index loads session list without N+1 queries" do
    project = create(:project, company: @company, owner: @user)
    tool = create(:tool, scope: project)
    sessions = create_list(:terminal_session, 2, :agent_session, user: @user, project: project)
    sessions.each do |s|
      s.tools << tool
      create(:session_log, terminal_session: s)
    end

    get company_sessions_path
    assert_inertia_page "Company/Sessions/Index"
  end

  test "index loads a page of hosted sessions without N+1 queries or unused eager loading" do
    project = create(:project, company: @company, owner: @user)
    create_list(:terminal_session, 2, :agent_session, user: @user, project: project)

    get company_sessions_path
    assert_inertia_page "Company/Sessions/Index"

    assert_equal [ nil, nil ], inertia.props[:sessions].as_json.map { |row| row["runner"] }
  end

  test "index loads the runner badges of sessions on runners without N+1 queries" do
    project = create(:project, company: @company, owner: @user)
    company_runner = create(:runner, company: @company, created_by: @user, name: "Company box")
    project_runner = create(:runner, company: @company, project: project, created_by: @user, name: "Project box")
    create(:terminal_session, :agent_session, user: @user, project: project)
    [ company_runner, company_runner, project_runner ].each do |runner|
      create(:terminal_session, :agent_session, user: @user, project: project, runner: runner)
    end

    get company_sessions_path
    assert_inertia_page "Company/Sessions/Index"

    badges = inertia.props[:sessions].as_json.map { |row| row["runner"] }
    assert_equal [ "Project box", "Company box", "Company box", nil ], badges.map { |badge| badge&.dig("name") }
    assert_equal %w[deleted id name runnerType], badges.first.keys.sort
  end

  test "index exposes the Sessions & Runs props: type, total and user options" do
    project = create(:project, company: @company, owner: @user)
    create(:terminal_session, :agent_session, user: @user, project: project)

    get company_sessions_path
    assert_response :success

    assert_equal "all", inertia.props[:filters][:type]
    assert_equal 1, inertia.props[:total]
    assert_equal [ @user.id ], inertia.props[:userOptions].map { |u| u[:id] }
  end

  test "index type=run keeps only workflow-step sessions; type=solo keeps only standalone" do
    project = create(:project, company: @company, owner: @user)
    solo = create(:terminal_session, :agent_session, user: @user, project: project)
    step = create(:terminal_session, user: @user, project: project, session_type: "workflow_step")

    get company_sessions_path(type: "run")
    assert_equal [ step.id ], inertia.props[:sessions].map { |s| s[:id] }

    get company_sessions_path(type: "solo")
    assert_equal [ solo.id ], inertia.props[:sessions].map { |s| s[:id] }
  end

  test "index status filter maps the shared vocabulary onto internal states" do
    project = create(:project, company: @company, owner: @user)
    running = create(:terminal_session, :agent_session, :running, user: @user, project: project)
    create(:terminal_session, :agent_session, :collected, user: @user, project: project)

    get company_sessions_path(status: "running")
    assert_equal [ running.id ], inertia.props[:sessions].map { |s| s[:id] }
  end

  test "index sorts by the q[s] column and echoes the sort back" do
    project = create(:project, company: @company, owner: @user)
    cheap = create(:terminal_session, :agent_session, user: @user, project: project, cost_cents: 10)
    pricey = create(:terminal_session, :agent_session, user: @user, project: project, cost_cents: 900)

    get company_sessions_path(q: { s: "cost_cents desc" })
    assert_equal [ pricey.id, cheap.id ], inertia.props[:sessions].map { |s| s[:id] }
    assert_equal "cost_cents desc", inertia.props[:query][:s]

    get company_sessions_path
    assert_equal "created_at desc", inertia.props[:query][:s]
  end

  test "index narrows to a date range and a project" do
    travel_to Time.zone.parse("2026-10-08 12:00") do
      project = create(:project, company: @company, owner: @user)
      other_project = create(:project, company: @company, owner: @user)
      inside = create(:terminal_session, :agent_session, user: @user, project: project,
                                                         created_at: Time.zone.parse("2026-10-01 10:00"))
      create(:terminal_session, :agent_session, user: @user, project: project,
                                                created_at: Time.zone.parse("2026-09-01 10:00"))
      create(:terminal_session, :agent_session, user: @user, project: other_project,
                                                created_at: Time.zone.parse("2026-10-01 10:00"))

      get company_sessions_path(project_id: project.id, q: { created_from: "2026-09-24", created_until: "2026-10-01" })

      assert_equal [ inside.id ], inertia.props[:sessions].map { |s| s[:id] }
      assert_equal 1, inertia.props[:total]
      assert_equal({ createdFrom: "2026-09-24", createdUntil: "2026-10-01", s: "created_at desc" },
                   inertia.props[:query].symbolize_keys)
      assert_equal [ project.id, other_project.id ].sort, inertia.props[:projectOptions].map { |p| p[:id] }.sort
    end
  end

  test "index ignores a q that is not a hash" do
    get company_sessions_path(q: "cost_cents")
    assert_response :success
    assert_equal "created_at desc", inertia.props[:query][:s]
  end

  test "index search on the prompt does not leak a private session's hidden prompt" do
    project = create(:project, company: @company, owner: @user)
    other = create(:user, :employee, :onboarding_completed, company: @company,
                                                            share_active_sessions: false,
                                                            share_completed_sessions: false)
    hidden = create(:terminal_session, :agent_session, :running, user: other, project: project,
                                                                 initial_prompt: "migrate the payroll ledger")
    mine = create(:terminal_session, :agent_session, user: @user, project: project,
                                                     initial_prompt: "migrate the payroll ledger")

    get company_sessions_path(search: "payroll ledger")
    ids = inertia.props[:sessions].map { |s| s[:id] }
    assert_includes ids, mine.id
    assert_not_includes ids, hidden.id
  end

  test "show renders session detail page" do
    session = create(:terminal_session, user: @user, project: create(:project, company: @company, owner: @user))
    get company_session_path(session)
    assert_inertia_page "Company/Sessions/Show"
  end

  test "index is denied for an employee (non-admin)" do
    employee = create(:user, :employee, :onboarding_completed, company: @company,
                                                               password: AuthHelper::TEST_PASSWORD)
    sign_in_as(employee)

    get company_sessions_path

    # Authorization gate fires: 302 redirect + not-authorized alert (not a 403 — see design doc
    # DECISION 1), landing on root_path (redirect_back fallback, no Referer in the request).
    assert_response :redirect
    assert_redirected_to root_path
    assert_equal "You are not authorized to perform this action.", flash[:alert]
  end

  test "show is denied for an employee (non-admin)" do
    session = create(:terminal_session, user: @user, project: create(:project, company: @company, owner: @user))
    employee = create(:user, :employee, :onboarding_completed, company: @company,
                                                               password: AuthHelper::TEST_PASSWORD)
    sign_in_as(employee)

    get company_session_path(session)

    assert_response :redirect
    assert_redirected_to root_path
    assert_equal "You are not authorized to perform this action.", flash[:alert]
  end
end
