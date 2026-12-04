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

  test "UC-2.11: there is no Workers page outside SaaS" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))
    sign_in_as(@admin)

    get company_workers_path

    assert_response :not_found
  end
end
