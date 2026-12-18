# frozen_string_literal: true

require "test_helper"

# Which of a project's waiting sessions gets the next worker it receives
# (docs/design/worker-priorities.md §5, use cases UC-4.1 to UC-4.13). The board
# of §5.4: task A (Monday, Review), B (Tuesday, Build, first) and C (Wednesday,
# Build, second, high); sessions join in the order C, B, A; one worker.
class SessionAdmissionQueueOrderTest < ActiveSupport::TestCase
  setup do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company, name: "SDLC")
    with_company_limit(@company, 1)
    @busy = enqueue(create(:terminal_session, user: @user, project: @project, session_type: "workflow_step"))
    SessionAdmissionService.drain!

    board = create(:board, project: @project)
    _todo, build, review = create_list(:board_column, 3, board: board)
    monday = Time.zone.parse("2026-11-30 10:00")
    @a = create(:board_task, board: board, board_column: review, created_at: monday)
    @b = create(:board_task, board: board, board_column: build, position: 1, created_at: monday + 1.day)
    @c = create(:board_task, board: board, board_column: build, position: 2, created_at: monday + 2.days,
                             priority: :high)
  end

  def enqueue(session) = SessionAdmissionService.enqueue!(session)

  def order!(order) = @project.update!(queue_order: order)

  # A workflow step's session for the task, or for a run with no task.
  def session_for(task, project: @project, run_created_at: Time.current)
    run = create(:workflow_run, project: project, user: @user, board_task: task, created_at: run_created_at)
    session = create(:terminal_session, user: @user, project: project, session_type: "workflow_step")
    create(:step_run, workflow_run: run, terminal_session: session)
    enqueue(session)
  end

  def join_c_b_a = [ @c, @b, @a ].map { |task| session_for(task) }

  def next_grant
    SessionAdmissionService.release!(SessionAdmission.occupied.order(:admitted_at, :id).first)
    SessionAdmission.find(SessionAdmissionService.drain!.sole)
  end

  def grants(count) = count.times.map { next_grant }

  test "UC-4.1: in order of arrival the sessions start as they joined" do
    order!(:arrival)
    c, b, a = join_c_b_a

    assert_equal [ c, b, a ], grants(3)
  end

  test "UC-4.2: oldest work first starts the task filed first" do
    order!(:oldest_work)
    c, b, a = join_c_b_a

    assert_equal [ a, b, c ], grants(3)
  end

  test "UC-4.3: furthest along first starts the task furthest right, then the higher in its column" do
    order!(:furthest_along)
    c, b, a = join_c_b_a

    assert_equal [ a, b, c ], grants(3)
  end

  test "furthest along reads the project's column order, so a later board's own column is further right" do
    release = create(:board, project: @project)
    release.place!(@a.board_column)
    deploy = create(:board_column, board: release)
    order!(:furthest_along)
    c, b, a = join_c_b_a
    d = session_for(create(:board_task, board_column: deploy))

    assert_equal [ d, a, b, c ], grants(4)
  end

  test "UC-4.4: task priority first starts the highest priority, then the oldest work" do
    order!(:task_priority)
    c, b, a = join_c_b_a

    assert_equal [ c, a, b ], grants(3)
  end

  test "UC-4.5: under any order a session a person opened runs next" do
    order!(:furthest_along)
    join_c_b_a
    agent = enqueue(create(:terminal_session, user: @user, project: @project, session_type: "agent_session"))

    assert_equal agent, next_grant
  end

  test "UC-4.6: moved to top goes first, the latest move first, and passes no other project" do
    order!(:arrival)
    other = session_for(nil, project: create(:project, owner: @user, company: @company, name: "Marketing"))
    c, b = [ @c, @b ].map { |task| session_for(task) }

    assert SessionAdmissionService.move_to_top!(c)
    assert SessionAdmissionService.move_to_top!(b)

    assert_equal [ other, b, c ], grants(3)
  end

  test "UC-4.7: a session past the maximum wait goes first whatever the order" do
    order!(:task_priority)
    @a.update!(priority: :low)
    overdue = travel_to(61.minutes.ago) { session_for(@a) }
    high = session_for(@c)

    assert_equal [ overdue, high ], grants(2)
  end

  test "UC-4.8: under furthest along, runs with no task go after the task sessions, oldest run first" do
    order!(:furthest_along)
    slack = session_for(nil, run_created_at: 2.minutes.ago)
    manual = session_for(nil, run_created_at: 5.minutes.ago)
    b, a = [ @b, @a ].map { |task| session_for(task) }

    assert_equal [ a, b, manual, slack ], grants(4)
  end

  test "UC-4.9: switching the order reorders the sessions already waiting" do
    order!(:arrival)
    c, b, a = join_c_b_a

    order!(:oldest_work)

    assert_equal [ a, b, c ], grants(3)
  end

  test "switching the order writes the waiting sessions' new places in one statement" do
    order!(:arrival)
    join_c_b_a

    assert_queries_match(/UPDATE "session_admissions"/, count: 1) { order!(:oldest_work) }
    assert_no_queries_match(/UPDATE "session_admissions"/) { SessionAdmissionKey.recompute!(@project) }
  end

  test "UC-4.10: raising a waiting task's priority moves its session up at once" do
    order!(:task_priority)
    c, b, a = join_c_b_a

    @b.update!(priority: :critical)

    assert_equal [ b, c, a ], grants(3)
  end

  test "moving a waiting task to the top of the rightmost column moves its session up under furthest along" do
    order!(:furthest_along)
    c, _, _ = join_c_b_a

    @c.update!(board_column: @a.board_column, position: 0)

    assert_equal c, grants(1).sole
  end

  test "UC-4.11: a project created where we host starts with oldest work first, elsewhere with arrival" do
    assert_equal "oldest_work", create(:project, owner: @user, company: @company).queue_order
    assert_equal "arrival", Project.columns_hash["queue_order"].default, "projects from before keep the order of arrival"

    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))
    assert_equal "arrival", create(:project, owner: @user, company: @company).queue_order
  end

  test "UC-4.13: a session queued by a pod from before the deploy is started, with nothing failing" do
    order!(:oldest_work)
    c, b = [ @c, @b ].map { |task| session_for(task) }
    c.update_columns(queue_class: 2, order_bucket: 0, order_key: 0)

    assert_equal [ c, b ].sort_by(&:id), grants(2).sort_by(&:id)
  end

  test "the forecast lists a project's sessions in its order" do
    order!(:oldest_work)
    join_c_b_a
    predicted = SessionAdmissionForecast.new(@company.id).waiting.map(&:admission)

    assert_equal predicted, grants(predicted.size)
  end

  test "outside SaaS a project's sessions start as they joined, a person's agent session too" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))
    c, b = [ @c, @b ].map { |task| session_for(task) }
    agent = enqueue(create(:terminal_session, user: @user, project: @project, session_type: "agent_session"))

    assert_equal [ c, b, agent ], grants(3)
  end
end
