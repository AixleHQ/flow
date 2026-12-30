# frozen_string_literal: true

require "test_helper"

# Telling a company's admins that its queue waits behind an interactive session
# (docs/design/worker-priorities.md §8.1).
class WorkerQueueNoticeTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    @company = create(:company)
    @owner = create(:user, :owner, company: @company, name: "Olga")
    @admin = create(:user, :admin, company: @company, name: "Ada")
    @employee = create(:user, :employee, company: @company, name: "Ivan Kern")
    @project = create(:project, company: @company, owner: @employee, visibility: "private")
    with_company_limit(@company, 1)
  end

  def enqueue(**attrs)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @employee, project: @project, **attrs))
  end

  def hold_worker(since:, mode: "interactive", **attrs)
    admission = nil
    travel_to(since) do
      admission = enqueue(session_type: "agent_session", mode: mode, **attrs)
      SessionAdmissionService.drain!
      put_session_in_state!(admission.terminal_session, "ready")
    end
    admission
  end

  def wait_for_worker(since:) = travel_to(since) { enqueue }

  def check
    perform_enqueued_jobs(only: Notifications::FanOutJob) { WorkerQueueNotice.check }
  end

  def notices(user = @admin) = Notification.where(user: user, kind: "workers.held_up").order(:id)
  def text(item) = item.kind_definition.title(item).pluck(:text).join

  test "admins and owners are told what waits and who holds the workers, a hidden project's person included" do
    hold_worker(since: 245.minutes.ago)
    wait_for_worker(since: 16.minutes.ago)

    check

    assert_equal [ @owner, @admin ].to_set, Notification.where(kind: "workers.held_up").map(&:user).to_set
    notice = notices.sole
    assert_equal "1 session has waited 16 min for a worker. The only worker is busy. " \
                 "An interactive session holds it: Ivan Kern for 4 h 5 min", text(notice)
    assert_predicate notice, :needs_action?
    assert_equal "/company/#{@company.slug}/workers", notice.kind_definition.target_path(notice)
  end

  test "the longest holders are named and the rest are counted" do
    with_company_limit(@company, 4)
    [ 50, 40, 30, 20 ].each { |minutes| hold_worker(since: minutes.minutes.ago) }
    wait_for_worker(since: 18.minutes.ago)
    wait_for_worker(since: 2.minutes.ago)

    check

    assert_equal "2 sessions wait for a worker, the longest for 18 min. All 4 workers are busy. " \
                 "Interactive sessions hold 4: Ivan Kern for 50 min, Ivan Kern for 40 min, Ivan Kern for 30 min and 1 more",
                 text(notices.sole)
  end

  test "nobody is told before a session has waited 15 minutes" do
    hold_worker(since: 4.hours.ago)
    wait_for_worker(since: 14.minutes.ago)

    check

    assert_empty notices
  end

  test "a queue behind automatic sessions, or behind a session opened just now, is not told about" do
    with_company_limit(@company, 2)
    hold_worker(since: 4.hours.ago, mode: "non_interactive", initial_prompt: "go")
    hold_worker(since: 5.minutes.ago)
    wait_for_worker(since: 20.minutes.ago)

    check

    assert_empty notices
  end

  test "a project at its own maximum is not told about: freeing a worker would not help it" do
    with_company_limit(@company, 4)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 1, guaranteed_sessions: nil)
    hold_worker(since: 4.hours.ago)
    wait_for_worker(since: 1.hour.ago)

    check

    assert_empty notices
  end

  test "one queue is told about once, and the notice closes when the worker is free" do
    held = hold_worker(since: 4.hours.ago)
    wait_for_worker(since: 20.minutes.ago)

    3.times { check }
    assert_equal 1, notices.sole.count

    SessionAdmissionService.release!(held)
    check

    assert_predicate notices.sole, :resolved?
    assert_equal "No session waits behind an interactive session any more", text(notices.sole)
  end

  test "a queue that fills again within the hour waits for the hour to pass" do
    held = hold_worker(since: 4.hours.ago)
    following = travel_to(20.minutes.ago) { enqueue(session_type: "agent_session", mode: "interactive") }
    check
    notices.update_all(read_at: Time.current)
    SessionAdmissionService.release!(held)
    check
    SessionAdmissionService.drain!
    put_session_in_state!(following.terminal_session, "ready")
    enqueue

    travel(30.minutes) { check }
    assert_equal 1, notices.count

    travel(61.minutes) { check }
    assert_equal [ true, false ], notices.map(&:resolved?)
  end

  test "a self-hosted installation, which has no Workers page, tells nobody" do
    hold_worker(since: 4.hours.ago)
    wait_for_worker(since: 20.minutes.ago)
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))

    check

    assert_empty notices
  end

  test "the queue's own pass each minute checks it" do
    hold_worker(since: 4.hours.ago).update!(launch_state: "acknowledged")
    wait_for_worker(since: 20.minutes.ago)
    TemporalService.stubs(:enabled?).returns(false)

    perform_enqueued_jobs(only: Notifications::FanOutJob) { run_activity(Activities::Session::ReconcileAdmissionsActivity) }

    assert_equal 1, notices.count
  end
end
