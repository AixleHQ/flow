# frozen_string_literal: true

require "test_helper"

class Usage::WorkerWaitsTest < ActiveSupport::TestCase
  setup do
    @hour = Time.utc(2026, 10, 14, 10)
    @range = Time.utc(2026, 10, 14)..Time.utc(2026, 10, 14).end_of_day
    @company = create(:company, :subscribed)
    @owner = create(:user, company: @company)
    @alpha = create(:project, company: @company, owner: @owner, name: "Alpha")
    @beta = create(:project, company: @company, owner: @owner, name: "Beta")
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 2)
    @pools = {}
  end

  def admission(project, created:, admitted: nil, released: nil)
    pool = @pools[project.id] ||= SessionAdmissionPool.create!(key: "project:#{project.id}", limit: 4, policy_revision: 1)
    session = create(:terminal_session, :agent_session, project: project, user: @owner)
    SessionAdmission.create!(terminal_session: session, session_admission_pool: pool,
                             created_at: created, admitted_at: admitted, released_at: released)
  end

  # One closed hour with this many workers offered throughout.
  def offered(workers, at: @hour, company: @company)
    CompanyUsageHour.create!(company: company, period_start: at, billing_class: "paying", computed_at: at + 70.minutes,
                             limit_min: workers, limit_max: workers, offered_seconds: workers * 3_600)
  end

  # Holds one worker of a project from the start of the hour for `minutes`.
  def busy(project, minutes: 60)
    admission(project, created: @hour, admitted: @hour, released: @hour + minutes.minutes)
  end

  def waits(range: @range) = Usage::WorkerWaits.call(company: @company, range: range)

  test "adds up the waits that began with every worker of the company busy" do
    offered(2)
    busy(@alpha, minutes: 30)
    busy(@beta)
    admission(@alpha, created: @hour + 10.minutes, admitted: @hour + 30.minutes, released: @hour + 40.minutes)
    admission(@beta, created: @hour + 20.minutes, admitted: @hour + 60.minutes)

    result = waits

    assert_equal 2, result.sessions
    assert_equal 60.minutes, result.seconds
    assert_equal 30.minutes, result.median, "halfway between 20 and 40 minutes"
    assert_equal 39.minutes, result.p95
  end

  test "a session that waited while a worker was free is not counted" do
    offered(2)
    busy(@alpha)
    admission(@beta, created: @hour + 5.minutes, admitted: @hour + 45.minutes)

    assert_nil waits
  end

  test "a session held back by its project's own maximum is not counted: more workers would not start it" do
    SessionConcurrencyLimit.set!(scope: @alpha, max_sessions: 1, guaranteed_sessions: nil)
    offered(2)
    busy(@alpha)
    busy(@beta)
    admission(@alpha, created: @hour + 10.minutes, admitted: @hour + 60.minutes)
    admission(@beta, created: @hour + 10.minutes, admitted: @hour + 60.minutes)

    assert_equal [ @beta.id ], waits.projects.map(&:id)
  end

  test "a project whose maximum is all of the company's workers waits for the company" do
    SessionConcurrencyLimit.set!(scope: @alpha, max_sessions: 2, guaranteed_sessions: nil)
    offered(2)
    2.times { busy(@alpha) }
    admission(@alpha, created: @hour + 10.minutes, admitted: @hour + 60.minutes)

    assert_equal 1, waits.sessions
  end

  test "a short spike shows nothing" do
    offered(2)
    2.times { busy(@alpha, minutes: 14) }
    admission(@alpha, created: @hour + 10.minutes, admitted: @hour + 14.minutes)

    assert_nil waits
  end

  test "projects come with the most time waited first, and each hour holds the sessions that joined in it" do
    offered(2)
    offered(2, at: @hour + 1.hour)
    2.times { busy(@alpha, minutes: 150) }
    admission(@alpha, created: @hour + 50.minutes, admitted: @hour + 60.minutes)
    admission(@beta, created: @hour + 55.minutes, admitted: @hour + 90.minutes)
    admission(@beta, created: @hour + 70.minutes, admitted: @hour + 100.minutes)

    result = waits

    assert_equal [ [ @beta.id, 2, 65.minutes ], [ @alpha.id, 1, 10.minutes ] ],
                 result.projects.map { |project| [ project.id, project.sessions, project.seconds ] }
    assert_equal [ [ @hour, 2, 45.minutes ], [ @hour + 1.hour, 1, 30.minutes ] ],
                 result.hours.map { |hour| [ hour.at, hour.sessions, hour.seconds ] }
  end

  test "workers held since before the period count as busy, and a wait from before it does not count" do
    offered(2)
    2.times { admission(@alpha, created: @hour - 2.hours, admitted: @hour - 2.hours, released: @hour + 1.hour) }
    admission(@beta, created: @hour - 1.hour, admitted: @hour + 1.hour)
    admission(@beta, created: @hour + 10.minutes, admitted: @hour + 1.hour)

    result = waits(range: @hour..(@hour + 2.hours))

    assert_equal [ 1, 50.minutes ], [ result.sessions, result.seconds ]
  end

  test "a company with more workers than were busy then has no wait at its current workers" do
    offered(2)
    2.times { busy(@alpha) }
    admission(@alpha, created: @hour + 10.minutes, admitted: @hour + 60.minutes)

    assert_equal 50.minutes, waits.longest_at_current_workers

    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 3)

    assert_equal 1, waits.sessions
    assert_nil waits.longest_at_current_workers
  end

  test "a company without a limit, and another company's waits, show nothing" do
    other = create(:company, :subscribed)
    offered(2, company: other)
    CompanyUsageHour.create!(company: @company, period_start: @hour, billing_class: "managed", computed_at: @hour + 70.minutes,
                             unlimited_seconds: 3_600)
    2.times { busy(@alpha) }
    admission(@alpha, created: @hour + 10.minutes, admitted: @hour + 60.minutes)

    assert_nil waits
    assert_nil Usage::WorkerWaits.call(company: other, range: @range)
  end
end
