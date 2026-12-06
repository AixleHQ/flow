# frozen_string_literal: true

require "test_helper"

# Where a waiting session stands and why (docs/design/worker-priorities.md
# §6.5, use cases UC-2.3 to UC-2.6 and UC-2.11).
class SessionAdmissionForecastTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @sdlc = create(:project, owner: @user, company: @company, name: "SDLC")
    @marketing = create(:project, owner: @user, company: @company, name: "Marketing")
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
  end

  def enqueue(project)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: project))
  end

  def forecast = SessionAdmissionForecast.new(@company.id)

  def finish_oldest_running
    SessionAdmissionService.release!(SessionAdmission.occupied.order(:admitted_at, :id).first)
  end

  test "UC-2.3: the waiting list is the order the drain starts them in as workers free one by one" do
    with_company_limit(@company, 2)
    [ @sdlc, @marketing, @marketing, @sdlc, @marketing ].each { |project| enqueue(project) }
    SessionAdmissionService.drain!

    predicted = forecast.waiting
    assert_equal [ 1, 2, 3 ], predicted.map(&:position)
    assert_equal [ "company_full" ] * 3, predicted.map(&:cause)

    started = predicted.size.times.flat_map do
      finish_oldest_running
      SessionAdmissionService.drain!
    end
    assert_equal predicted.map { |entry| entry.admission.id }, started
  end

  test "UC-2.3: with every worker busy, a project still owed its guarantee is listed next, whatever the priorities" do
    with_company_limit(@company, 2)
    2.times { enqueue(@marketing) }
    SessionAdmissionService.drain!
    @marketing.update!(worker_priority: "high")
    @sdlc.update!(worker_priority: "low")
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: nil, guaranteed_sessions: 1)
    marketing = enqueue(@marketing)
    sdlc = enqueue(@sdlc)

    predicted = forecast.waiting
    assert_equal [ sdlc, marketing ], predicted.map(&:admission)

    started = predicted.size.times.flat_map do
      finish_oldest_running
      SessionAdmissionService.drain!
    end
    assert_equal predicted.map { |entry| entry.admission.id }, started
  end

  test "the sessions the next drain starts come first, with no cause, then the rest" do
    with_company_limit(@company, 3)
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: 1, guaranteed_sessions: nil)
    sdlc_first, sdlc_second, *marketing = [ @sdlc, @sdlc, @marketing, @marketing, @marketing ].map { |project| enqueue(project) }

    predicted = forecast.waiting

    assert_equal [ sdlc_first, marketing[0], marketing[1], sdlc_second, marketing[2] ], predicted.map(&:admission)
    assert_equal [ nil, nil, nil, "project_max", "company_full" ], predicted.map(&:cause)
    assert_equal predicted.first(3).map { |entry| entry.admission.id }, SessionAdmissionService.drain!
  end

  test "UC-2.4: when every worker is busy, a queued session says so, with the number and its place" do
    with_company_limit(@company, 4)
    4.times { enqueue(@marketing) }
    enqueue(@sdlc)
    mine = enqueue(@sdlc)
    SessionAdmissionService.drain!

    wait = SessionAdmissionForecast.wait_for(mine.terminal_session)

    assert_equal({ cause: "company_full", position: 2, workers: 4, project_max: 4 }, wait)
  end

  test "UC-2.5: a project at its maximum says the maximum" do
    with_company_limit(@company, 4)
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: 2, guaranteed_sessions: nil)
    3.times { enqueue(@sdlc) }
    SessionAdmissionService.drain!

    wait = SessionAdmissionForecast.wait_for(SessionAdmission.where(admitted_at: nil).sole.terminal_session)

    assert_equal "project_max", wait[:cause]
    assert_equal 2, wait[:project_max]
  end

  test "UC-2.6: idle workers kept for another project are named as such" do
    with_company_limit(@company, 4)
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: nil, guaranteed_sessions: 2)
    3.times { enqueue(@marketing) }
    SessionAdmissionService.drain!

    wait = SessionAdmissionForecast.wait_for(SessionAdmission.where(admitted_at: nil).sole.terminal_session)

    assert_equal "guaranteed_elsewhere", wait[:cause]
  end

  test "a session that has its worker, or one outside a project, is not waiting" do
    with_company_limit(@company, 4)
    running = enqueue(@sdlc)
    SessionAdmissionService.drain!
    login = SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: nil))

    assert_nil SessionAdmissionForecast.wait_for(running.terminal_session)
    assert_nil SessionAdmissionForecast.wait_for(login.terminal_session)
    assert_equal [ running ], forecast.running.to_a
  end

  test "UC-2.11: outside SaaS nothing is forecast" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))
    with_company_limit(@company, 1)
    2.times { enqueue(@sdlc) }
    SessionAdmissionService.drain!

    assert_nil SessionAdmissionForecast.wait_for(SessionAdmission.where(admitted_at: nil).sole.terminal_session)
  end
end
