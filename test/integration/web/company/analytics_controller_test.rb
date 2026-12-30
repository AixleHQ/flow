# frozen_string_literal: true

require "test_helper"

class Web::Company::AnalyticsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    sign_in_as(@user)
  end

  test "index renders analytics page with default scope and period" do
    get company_analytics_path
    assert_inertia_page "Company/Analytics/AnalyticsPage"
    assert_inertia_props scope: "company", period: "30d"
  end

  test "index is denied for an employee (non-admin)" do
    employee = create(:user, :employee, :onboarding_completed, company: @company,
                                                               password: AuthHelper::TEST_PASSWORD)
    sign_in_as(employee)

    get company_analytics_path

    # Authorization gate fires: 302 redirect + not-authorized alert (not a 403 — see design doc
    # DECISION 1), landing on root_path (redirect_back fallback, no Referer in the request).
    assert_response :redirect
    assert_redirected_to root_path
    assert_equal "You are not authorized to perform this action.", flash[:alert]
  end

  test "index passes custom period" do
    get company_analytics_path(period: "7d")
    assert_inertia_page "Company/Analytics/AnalyticsPage"
    assert_inertia_props period: "7d"
  end

  test "index passes a custom range back to the picker" do
    travel_to Time.zone.parse("2026-10-08 12:00") do
      get company_analytics_path(period: "custom", from: "2026-09-24", to: "2026-10-07")
      assert_inertia_props period: "custom", from: "2026-09-24", to: "2026-10-07"
    end
  end

  test "index declares all analytics props as deferred" do
    get company_analytics_path

    assert_inertia_deferred_props :summary, :agent_activity, :sources, :cost_token, :workflow_costs,
                                  group: "analytics"
    assert_inertia_deferred_props :worker_waits, group: "workers"
  end

  test "deferred props resolve after partial reload" do
    get company_analytics_path
    assert_inertia_page "Company/Analytics/AnalyticsPage"

    inertia_load_deferred_props("analytics")

    assert_inertia_props summary: {
      totalSessions: 0,
      totalCostCents: 0,
      totalTokens: 0,
      avgCostCentsPerSession: 0,
      workflowsRun: 0,
      projectBreakdowns: []
    }
  end

  test "deferred props return real data when sessions exist" do
    session = build(:terminal_session, project: @project, user: @user,
                    session_type: "agent_session", agent_type: "coding")
    session.save!(validate: false)
    UsageStatistic.create!(
      terminal_session: session,
      cost_cents: 150,
      input_tokens: 1000, output_tokens: 500,
      cache_write_tokens: 0, cache_read_tokens: 0
    )

    get company_analytics_path
    inertia_load_deferred_props("analytics")

    assert_inertia_props do |props|
      props[:summary][:totalSessions] == 1 &&
        props[:summary][:totalCostCents] == 150 &&
        props[:summary][:totalTokens] == 1500 &&
        props[:summary][:projectBreakdowns].length == 1 &&
        props[:summary][:projectBreakdowns].first[:projectName] == @project.name &&
        props[:costToken][:totals][:totalCostCents] == 150 &&
        props[:workflowCosts][:timeSeries].empty?
    end
  end

  test "workflow_costs deferred prop resolves with workflow run data" do
    workflow = create(:workflow, :with_project_scope, scope: @project)
    run = create(:workflow_run, workflow: workflow, project: @project, user: @user)
    session = create(:terminal_session, user: @user, project: @project)
    step = create(:step, workflow: workflow)
    create(:step_run, workflow_run: run, step: step, terminal_session: session)
    UsageStatistic.create!(
      terminal_session: session,
      cost_cents: 250,
      input_tokens: 800, output_tokens: 400,
      cache_write_tokens: 0, cache_read_tokens: 0
    )

    get company_analytics_path
    inertia_load_deferred_props("analytics")

    assert_inertia_props do |props|
      series = props[:workflowCosts][:timeSeries]
      series.length == 1 &&
        series.first[:costCents] == 250 &&
        series.first[:totalTokens] == 1200 &&
        series.first[:date].match?(/\A\d{4}-\d{2}-\d{2}\z/)
    end
  end

  # One closed hour of a company with one worker, busy throughout, and a session
  # that joined ten minutes in and waited for it.
  def a_wait_for_the_only_worker(project: @project)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 1)
    hour = 1.day.ago.beginning_of_hour
    CompanyUsageHour.create!(company: @company, period_start: hour, billing_class: "paying", limit_min: 1, limit_max: 1,
                             offered_seconds: 3_600, computed_at: Time.current)
    pool = SessionAdmissionPool.create!(key: "project:#{project.id}", limit: 1, policy_revision: 1)
    [ [ hour, hour ], [ hour + 10.minutes, hour + 60.minutes ] ].each do |created, admitted|
      session = create(:terminal_session, :agent_session, project: project, user: project.owner)
      SessionAdmission.create!(terminal_session: session, session_admission_pool: pool, created_at: created,
                               admitted_at: admitted, released_at: admitted + 1.hour)
    end
    hour
  end

  def worker_waits(**params)
    get company_analytics_path(**params)
    inertia_load_deferred_props("workers")
    inertia.props[:workerWaits]
  end

  test "where we host, the page has what waited for the company's workers, with whom to ask for more" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    hour = a_wait_for_the_only_worker

    waits = worker_waits

    assert_equal [ 1, 3_000, 3_000, 3_000, "day" ],
                 waits.values_at(:sessions, :seconds, :medianSeconds, :p95Seconds, :bucket)
    assert_equal [ [ @project.name, 1, 3_000 ] ],
                 waits[:projects].map { |project| project.values_at(:projectName, :sessions, :seconds) }
    assert_equal [ [ hour.iso8601, 1, 3_000 ] ], waits[:hours].map { |row| row.values_at(:at, :sessions, :seconds) }
    assert_equal "ask_owner", waits[:addWorkers][:kind]
  end

  test "a project hidden from the reader is named for its owner in what waited" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    owner = create(:user, :employee, company: @company, name: "Robin Vale")
    a_wait_for_the_only_worker(project: create(:project, company: @company, owner: owner, visibility: "private"))

    assert_equal [ "Private project · Robin Vale" ], worker_waits[:projects].pluck(:projectName)
  end

  test "what waited is the whole company's, so My activity has none, and neither has an installation we do not host" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    a_wait_for_the_only_worker

    assert_nil worker_waits(scope: "user")

    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))

    assert_nil worker_waits
  end
end
