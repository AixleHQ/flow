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

  test "UC-2.8: a session of a project the member cannot open shows nothing about it" do
    2.times { enqueue(@marketing) }
    mine = enqueue(@sdlc)
    SessionAdmissionService.drain!

    sign_in_as(@employee)
    get company_workers_path

    assert_inertia_props do |props|
      assert_equal [ nil, nil ], props[:running].pluck("project")
      assert_equal [ { "id" => mine.id, "project" => { "id" => @sdlc.id, "name" => "SDLC" }, "position" => 1, "cause" => "company_full" } ],
                   props[:waiting].map { |row| row.slice("id", "project", "position", "cause") }
      assert_equal [ "SDLC" ], props[:projects].pluck("name"), "a project the member cannot open is not listed"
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
                   props[:projects].map { |p| p.values_at("name", "guaranteedSessions", "maxSessions") }
      assert_equal 1, props[:guaranteed]
      assert_not props[:guaranteesPaused]
    end
  end

  test "UC-5.1, UC-5.6: once every worker has been busy 5 minutes an admin is sent to add one, anyone else to ask" do
    with_company_limit(@company, 1)
    enqueue(@sdlc)
    SessionAdmissionService.drain!
    travel_to(6.minutes.ago) { enqueue(@sdlc) }

    sign_in_as(@admin)
    get company_workers_path
    assert_inertia_props { |props| assert_equal "card", props[:addWorkers]["kind"] }

    sign_in_as(@employee)
    get company_workers_path
    assert_inertia_props { |props| assert_equal "ask_admin", props[:addWorkers]["kind"] }
  end

  # == how a project gets workers, set here (§4.1) ==

  def limit_for(project) = SessionConcurrencyLimit.find_by(scope_type: "Project", scope_id: project.id)

  def save(project, priority: project.worker_priority, guaranteed: "", max: "")
    patch company_workers_project_path(project),
          params: { worker_settings: { priority: priority, guaranteed: guaranteed, max: max } }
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
    assert_match(/more than the maximum of 3/, Array(session["inertia_errors"][:guaranteed]).to_sentence)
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
    assert_inertia_props { |props| assert props[:projects].find { |p| p["name"] == "SDLC" }["setBeforeSplit"] }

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
    assert_inertia_props { |props| assert_equal [ true, true ], props[:waiting].pluck("canMove") }

    post company_workers_move_to_top_path(second)

    assert_redirected_to company_workers_path
    assert_equal "Moved to the top of SDLC's queue", flash[:notice]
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
