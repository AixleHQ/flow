# frozen_string_literal: true

require "test_helper"

# Company → Workers (docs/design/worker-priorities.md §7.1, use cases UC-2.8 to
# UC-2.11).
class Web::Company::WorkersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @admin = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @employee = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @sdlc = create(:project, company: @company, owner: @admin, name: "SDLC")
    @marketing = create(:project, company: @company, owner: @admin, name: "Marketing")
    @sdlc.add_collaborator(@employee)
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    with_company_limit(@company, 2)
  end

  def enqueue(project)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @admin, project: project))
  end

  test "UC-2.9: every member sees the page; only an admin may change how projects get workers" do
    sign_in_as(@employee)
    get company_workers_path
    assert_inertia_page "Company/Workers/WorkersPage"
    assert_inertia_props { |props| assert_not props[:canManage] }

    sign_in_as(@admin)
    get company_workers_path
    assert_inertia_props { |props| assert props[:canManage] }
  end

  test "the sidebar's project list stays whole beside the page's own rows" do
    sign_in_as(@admin)
    get company_workers_path

    assert_inertia_props do |props|
      assert_equal [ %w[Marketing active], %w[SDLC active] ], props[:projects].map { |p| p.values_at("name", "state") }
    end
  end

  test "UC-2.8: a session of a project the member cannot open shows whose it is and nothing about it" do
    2.times { enqueue(@marketing) }
    mine = enqueue(@sdlc)
    SessionAdmissionService.drain!

    sign_in_as(@employee)
    get company_workers_path

    assert_inertia_props do |props|
      assert_equal [ nil, nil ], props[:running].pluck("project")
      assert_equal [ @admin.name ] * 2, props[:running].pluck("person")
      assert_empty props[:running].flat_map(&:keys) & %w[sessionId agentSession workflowName stepName task]
      assert_equal [ { "id" => mine.id, "project" => { "id" => @sdlc.id, "name" => "SDLC" }, "position" => 1, "cause" => "company_full" } ],
                   props[:waiting].map { |row| row.slice("id", "project", "position", "cause") }
      assert_equal [ "SDLC" ], props[:projectWorkers].pluck("name"), "a project the member cannot open is not listed"
    end
  end

  test "a session a person waits on names them, and is not moved since it goes first anyway" do
    enqueue(@marketing)
    enqueue(@marketing)
    SessionAdmissionService.drain!
    opened = SessionAdmissionService.enqueue!(create(:terminal_session, user: @employee, project: @sdlc,
                                                                        session_type: "agent_session"))
    sign_in_as(@admin)

    get company_workers_path

    assert_inertia_props do |props|
      row = props[:waiting].find { |waiting| waiting["id"] == opened.id }
      assert_equal [ true, @employee.name, false ], row.values_at("agentSession", "person", "canMove")
      assert_equal SessionAdmissionPolicy.max_wait.in_minutes.to_i, props[:overdueMinutes]
    end
  end

  test "UC-2.10: with nothing waiting the page lists what runs and nothing about free workers" do
    enqueue(@sdlc)
    SessionAdmissionService.drain!
    sign_in_as(@admin)

    get company_workers_path

    assert_inertia_props do |props|
      assert_empty props[:waiting]
      assert_equal 1, props[:running].size
      assert_empty props.keys.grep(/idle|free|utili|history/i), "no idle-worker or utilisation figure (§7.5)"
    end
  end

  test "the projects' guarantees and maxima are listed with what is guaranteed in all" do
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: nil, guaranteed_sessions: 1)
    sign_in_as(@admin)

    get company_workers_path

    assert_inertia_props do |props|
      assert_equal [ [ "Marketing", nil, nil ], [ "SDLC", 1, nil ] ],
                   props[:projectWorkers].map { |p| p.values_at("name", "guaranteedSessions", "maxSessions") }
      assert_equal 1, props[:guaranteed]
      assert_not props[:guaranteesPaused]
    end
  end

  test "UC-5.1, UC-5.6: once every worker has been busy 5 minutes an owner is sent to add one, anyone else to ask" do
    with_company_limit(@company, 1)
    enqueue(@sdlc)
    SessionAdmissionService.drain!
    travel_to(6.minutes.ago) { enqueue(@sdlc) }

    sign_in_as(create(:user, :owner, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD))
    get company_workers_path
    assert_inertia_props { |props| assert_equal "card", props[:addWorkers]["kind"] }

    sign_in_as(@admin)
    get company_workers_path
    assert_inertia_props { |props| assert_equal "ask_owner", props[:addWorkers]["kind"] }

    sign_in_as(@employee)
    get company_workers_path
    assert_inertia_props { |props| assert_equal "ask_owner", props[:addWorkers]["kind"] }
  end

  # == how a project gets workers, set here (§4.1) ==

  def limit_for(project) = SessionConcurrencyLimit.find_by(scope_type: "Project", scope_id: project.id)

  def row(project, priority: project.worker_priority, guaranteed: "", max: "")
    { id: project.id, priority: priority, guaranteed: guaranteed, max: max }
  end

  def save(project, **values)
    patch company_workers_projects_path, params: { projects: [ row(project, **values) ] }
  end

  def refusal(project, field) = Array(session["inertia_errors"]["#{project.id}.#{field}"]).to_sentence

  test "an admin sets how a private project gets workers, seeing it only as its owner's" do
    sandbox = create(:project, company: @company, owner: @employee, name: "Sandbox", visibility: "private")
    @employee.update!(name: "Kim Lee")

    sign_in_as(@admin)
    get company_workers_path
    assert_inertia_props do |props|
      names = props[:projectWorkers].pluck(:name)
      assert_includes names, "Private project · Kim Lee"
      assert_not_includes names, "Sandbox"
    end

    save(sandbox, max: "1")
    assert_equal 1, limit_for(sandbox).max_sessions
    assert_equal "Saved how Private project · Kim Lee gets workers", flash[:notice]

    sign_in_as(@employee)
    get company_workers_path
    assert_inertia_props { |props| assert_includes props[:projectWorkers].pluck(:name), "Sandbox" }
  end

  test "UC-3.9: a company admin raises a project's priority and the next freed worker follows it" do
    with_company_limit(@company, 1)
    enqueue(@sdlc)
    SessionAdmissionService.drain!
    sdlc_waiting = enqueue(@sdlc)
    marketing_waiting = enqueue(@marketing)
    sign_in_as(@admin)

    save(@marketing, priority: "high")

    assert_redirected_to company_workers_path
    assert_equal "high", @marketing.reload.worker_priority
    SessionAdmissionService.release!(SessionAdmission.occupied.sole)
    assert_equal [ marketing_waiting.id ], SessionAdmissionService.drain!
    assert_nil sdlc_waiting.reload.admitted_at
  end

  test "UC-3.9: an employee cannot change how a project gets workers" do
    sign_in_as(@employee)

    save(@sdlc, priority: "high", guaranteed: "1")

    assert_redirected_to root_path
    assert_equal "You are not authorized to perform this action.", flash[:alert]
    assert_equal "normal", @sdlc.reload.worker_priority
    assert_nil limit_for(@sdlc)
  end

  test "UC-1.5: a maximum takes nothing from the company, so it saves when every worker is guaranteed elsewhere" do
    SessionConcurrencyLimit.set!(scope: @marketing, max_sessions: nil, guaranteed_sessions: 2)
    sign_in_as(@admin)

    save(@sdlc, max: "3")

    assert_equal [ nil, 3 ], limit_for(@sdlc).values_at(:guaranteed_sessions, :max_sessions)
  end

  test "UC-1.6: a guarantee above the maximum is refused under the guarantee, and nothing is saved" do
    with_company_limit(@company, 8)
    sign_in_as(@admin)

    save(@sdlc, priority: "high", guaranteed: "5", max: "3")

    assert_nil limit_for(@sdlc)
    assert_equal "normal", @sdlc.reload.worker_priority
    assert_match(/more than the maximum of 3/, refusal(@sdlc, :guaranteed))
  end

  test "several projects save in one go, or none of them does" do
    with_company_limit(@company, 4)
    sign_in_as(@admin)

    patch company_workers_projects_path,
          params: { projects: [ row(@sdlc, priority: "high", guaranteed: "2"), row(@marketing, priority: "low") ] }

    assert_equal "Saved how 2 projects get workers", flash[:notice]
    assert_equal %w[high low], [ @sdlc.reload.worker_priority, @marketing.reload.worker_priority ]
    assert_equal 2, limit_for(@sdlc).guaranteed_sessions

    patch company_workers_projects_path,
          params: { projects: [ row(@sdlc, priority: "low", guaranteed: "2"), row(@marketing, guaranteed: "9") ] }

    assert_match(/\S/, refusal(@marketing, :guaranteed))
    assert_equal "high", @sdlc.reload.worker_priority
    assert_nil limit_for(@marketing)
  end

  test "a guarantee moved from one project to another in the same save fits" do
    with_company_limit(@company, 2)
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: nil, guaranteed_sessions: 2)
    sign_in_as(@admin)

    patch company_workers_projects_path, params: { projects: [ row(@marketing, guaranteed: "2"), row(@sdlc) ] }

    assert_equal "Saved how 2 projects get workers", flash[:notice]
    assert_nil limit_for(@sdlc)
    assert_equal 2, limit_for(@marketing).guaranteed_sessions
  end

  test "a project of another company is not found" do
    elsewhere = create(:company)
    other = create(:project, company: elsewhere, owner: create(:user, :admin, company: elsewhere))
    sign_in_as(@admin)

    save(other, priority: "high")

    assert_response :not_found
    assert_equal "normal", other.reload.worker_priority
  end

  test "clearing both numbers removes the project's own row" do
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: 2, guaranteed_sessions: 1)
    sign_in_as(@admin)

    save(@sdlc)

    assert_nil limit_for(@sdlc)
  end

  test "a reservation from before the split keeps its mark until one of its numbers changes" do
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: 2)
    limit_for(@sdlc).update!(set_before_split: true)
    sign_in_as(@admin)

    get company_workers_path
    assert_inertia_props { |props| assert props[:projectWorkers].find { |p| p["name"] == "SDLC" }["setBeforeSplit"] }

    save(@sdlc, priority: "high", guaranteed: "2", max: "2")
    assert limit_for(@sdlc).set_before_split, "a new priority is not a review of the numbers"

    save(@sdlc, guaranteed: "", max: "2")
    assert_equal [ nil, 2, false ], limit_for(@sdlc).values_at(:guaranteed_sessions, :max_sessions, :set_before_split)
  end

  test "during the free trial only the priority changes" do
    @company.update!(billing_state: "trialing")
    sign_in_as(@admin)

    save(@sdlc, priority: "low", guaranteed: "1")

    assert_equal "low", @sdlc.reload.worker_priority
    assert_nil limit_for(@sdlc)
  end

  test "without a company limit an empty maximum means the deployment default, and only the maximum changes" do
    SessionConcurrencyLimit.where(scope_type: "Company", scope_id: @company.id).delete_all
    with_scope_defaults(project: 4)
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: 20)
    sign_in_as(@admin)

    get company_workers_path
    assert_inertia_props do |props|
      assert_nil props[:workers]
      assert_equal 4, props[:defaultMax]
    end

    save(@sdlc, priority: "high", guaranteed: "20", max: "10")
    assert_equal "normal", @sdlc.reload.worker_priority
    assert_equal [ 10, 10 ], limit_for(@sdlc).values_at(:guaranteed_sessions, :max_sessions),
                 "the kept guarantee is lowered under the new maximum"

    save(@marketing, guaranteed: "3")
    assert_nil limit_for(@marketing)
  end

  test "with a company limit an empty maximum means all of the company's workers" do
    sign_in_as(@admin)

    get company_workers_path

    assert_inertia_props { |props| assert_equal [ 2, 2 ], props.values_at(:workers, :defaultMax) }
  end

  # == Suspend: a worker held by an interactive session goes back to the queue (§7.1) ==

  def holding_worker(project, user:, **attrs)
    admission = SessionAdmissionService.enqueue!(
      create(:terminal_session, user: user, project: project, session_type: "agent_session", mode: "interactive",
                                temporal_workflow_id: "wf-1", **attrs)
    )
    SessionAdmissionService.drain!
    put_session_in_state!(admission.terminal_session, "ready")
    admission.reload
  end

  def running_row(admission)
    get company_workers_path
    inertia.props[:running].find { |row| row[:id] == admission.id }
  end

  test "an admin suspends a session of a project hidden from them, seeing only whose it is" do
    TemporalService.stubs(:send_signal)
    sandbox = create(:project, company: @company, owner: @employee, name: "Sandbox", visibility: "private")
    held = holding_worker(sandbox, user: @employee)
    sign_in_as(@admin)

    row = running_row(held)
    assert_equal [ nil, @employee.name, true, false ], row.values_at(:project, :person, :canSuspend, :mine)

    post company_workers_suspend_path(held)

    assert_redirected_to company_workers_path
    session = held.terminal_session.reload
    assert_equal [ "finishing", @admin ], [ session.state, Sessions::Suspension.requested_by(session) ]
    assert_equal [ false, true ], running_row(held).values_at(:canSuspend, :suspending)
  end

  test "a member suspends their own session here, and nobody else's" do
    TemporalService.stubs(:send_signal)
    mine = holding_worker(@sdlc, user: @employee)
    theirs = holding_worker(@sdlc, user: @admin)
    sign_in_as(@employee)

    assert_equal [ true, true ], running_row(mine).values_at(:canSuspend, :mine)
    assert_not running_row(theirs)[:canSuspend]

    post company_workers_suspend_path(theirs)
    assert_redirected_to root_path
    assert_equal "ready", theirs.terminal_session.reload.state

    post company_workers_suspend_path(mine)
    assert_redirected_to company_workers_path
    assert_equal "finishing", mine.terminal_session.reload.state
  end

  test "an automatic session is not offered for suspending, and a request for one says so" do
    automatic = holding_worker(@sdlc, user: @employee, mode: "non_interactive", initial_prompt: "go")
    sign_in_as(@admin)

    assert_not running_row(automatic)[:canSuspend]
    post company_workers_suspend_path(automatic)

    assert_redirected_to company_workers_path
    assert_equal "This session cannot be suspended", flash[:alert]
    assert_equal "ready", automatic.terminal_session.reload.state
  end

  test "the terminal's last activity comes after the page, for the sessions the viewer may suspend" do
    freeze_time
    stub_container_runtime.set_terminal_clients([ [ false, 40.minutes.ago ] ])
    mine = holding_worker(@sdlc, user: @employee, container_id: "c-1")
    holding_worker(@sdlc, user: @admin, container_id: "c-2")
    sign_in_as(@employee)

    get company_workers_path
    assert_not inertia.props.key?(:terminalPresence)

    get company_workers_path, headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Company/Workers/WorkersPage",
                                         "X-Inertia-Partial-Data" => "terminalPresence" }
    assert_equal [ { "id" => mine.id, "open" => true, "activeAt" => 40.minutes.ago.iso8601 } ],
                 JSON.parse(response.body).dig("props", "terminalPresence")
  end

  test "opening the page reads what the Inbox said about the queue" do
    notice = create(:notification, user: @admin, company: @company, kind: "workers.held_up", subject: @company)
    sign_in_as(@admin)

    get company_workers_path

    assert_not notice.reload.unread?
  end

  test "a session of another company is not found" do
    elsewhere = create(:company)
    owner = create(:user, :admin, company: elsewhere)
    with_company_limit(elsewhere, 1)
    held = holding_worker(create(:project, company: elsewhere, owner: owner), user: owner)
    sign_in_as(@admin)

    post company_workers_suspend_path(held)

    assert_response :not_found
    assert_equal "ready", held.terminal_session.reload.state
  end

  # == Move to top (§5.1) ==

  def waiting_pair(project)
    with_company_limit(@company, 1)
    enqueue(@marketing)
    SessionAdmissionService.drain!
    [ enqueue(project), enqueue(project) ]
  end

  test "UC-4.6: a member who can write to the project moves a waiting session to the top of its queue" do
    first, second = waiting_pair(@sdlc)
    sign_in_as(@employee)

    get company_workers_path
    assert_inertia_props do |props|
      assert_equal [ [ first.id, false ], [ second.id, true ] ], props[:waiting].map { |row| row.values_at("id", "canMove") },
                   "the session its project starts next gains nothing from a move"
    end

    post company_workers_move_to_top_path(second)

    assert_redirected_to company_workers_path
    assert_equal "Moved to the top of SDLC's queue", flash[:notice]
    get company_workers_path
    assert_inertia_props { |props| assert_equal [ [ second.id, false ], [ first.id, true ] ], props[:waiting].map { |row| row.values_at("id", "canMove") } }
    SessionAdmissionService.release!(SessionAdmission.occupied.sole)
    assert_equal [ second.id ], SessionAdmissionService.drain!
    assert_nil first.reload.admitted_at
  end

  test "UC-4.6: a session of a project the member cannot open cannot be moved" do
    _first, second = waiting_pair(@marketing)
    sign_in_as(@employee)

    get company_workers_path
    assert_inertia_props { |props| assert_equal [ false, false ], props[:waiting].pluck("canMove") }

    post company_workers_move_to_top_path(second)

    assert_redirected_to root_path
    assert_equal SessionAdmissionKey::ORDINARY, second.reload.queue_class
  end

  test "UC-4.6: a company viewer cannot move a session" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @sdlc.add_collaborator(viewer)
    _first, second = waiting_pair(@sdlc)
    sign_in_as(viewer)

    post company_workers_move_to_top_path(second)

    assert_redirected_to root_path
    assert_equal SessionAdmissionKey::ORDINARY, second.reload.queue_class
  end

  test "UC-2.11: there is no Workers page outside SaaS" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))
    sign_in_as(@admin)

    get company_workers_path

    assert_response :not_found
  end
end
