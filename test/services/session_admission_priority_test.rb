# frozen_string_literal: true

require "test_helper"

# Which project gets the next shared worker (docs/design/worker-priorities.md
# §4.3, use cases UC-3.1 to UC-3.8).
class SessionAdmissionPriorityTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @high = create(:project, owner: @user, company: @company, name: "SDLC", worker_priority: :high)
    @normal = create(:project, owner: @user, company: @company, name: "Marketing")
    @low = create(:project, owner: @user, company: @company, name: "Operations", worker_priority: :low)
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    with_company_limit(@company, 1)
    @busy = enqueue(@normal)
    SessionAdmissionService.drain!
  end

  def enqueue(project, type: "workflow_step")
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: project, session_type: type))
  end

  # Frees the worker the oldest running session holds, then lets the drain hand
  # it on, and says which session got it.
  def next_grant
    SessionAdmissionService.release!(SessionAdmission.occupied.order(:admitted_at, :id).first)
    SessionAdmission.find(SessionAdmissionService.drain!.sole)
  end

  test "UC-3.1: a freed shared worker goes to High, then Normal, then Low" do
    low = enqueue(@low)
    normal = enqueue(@normal)
    high = enqueue(@high)

    assert_equal [ high, normal, low ], 3.times.map { next_grant }
  end

  test "UC-3.2: a session that has waited past the maximum wait goes ahead of a higher priority" do
    overdue = travel_to(61.minutes.ago) { enqueue(@low) }
    high = enqueue(@high)

    assert_equal [ overdue, high ], 2.times.map { next_grant }
  end

  test "UC-3.3: a person waiting on an agent session goes ahead of any priority" do
    step = enqueue(@high)
    agent = enqueue(@low, type: "agent_session")

    assert_equal [ agent, step ], 2.times.map { next_grant }
  end

  test "UC-3.4: between projects of one priority the session that joined first goes first" do
    marketing = enqueue(@normal)
    other = enqueue(create(:project, owner: @user, company: @company, name: "Support"))
    later = enqueue(@normal)

    assert_equal [ marketing, other, later ], 3.times.map { next_grant }
  end

  test "UC-3.5: a project below its guarantee gets its guaranteed worker, whatever its priority" do
    with_company_limit(@company, 2)
    SessionConcurrencyLimit.set!(scope: @low, max_sessions: nil, guaranteed_sessions: 1)
    enqueue(@high)
    operations = enqueue(@low)

    assert_includes SessionAdmissionService.drain!, operations.id
  end

  test "the deployment sets how long a wait is too long" do
    Settings.session_admission.stubs(:max_wait_minutes).returns(10)
    overdue = travel_to(11.minutes.ago) { enqueue(@low) }
    high = enqueue(@high)

    assert_equal [ overdue, high ], 2.times.map { next_grant }
  end

  test "UC-3.6: once every project has waited past the maximum wait, the longest wait goes first" do
    low, normal, high = travel_to(2.hours.ago) { [ @low, @normal, @high ].map { |project| enqueue(project) } }

    assert_equal [ low, normal, high ], 3.times.map { next_grant }
  end

  test "UC-3.7: outside SaaS sessions start in the order they joined" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))
    low = enqueue(@low)
    agent = enqueue(@normal, type: "agent_session")
    high = enqueue(@high)

    assert_equal [ low, agent, high ], 3.times.map { next_grant }
  end

  test "UC-3.8: agent logins start at once, two per person, while the company's workers are busy" do
    enqueue(@high)
    logins = 3.times.map { SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: nil)) }

    assert_equal logins.first(2).map(&:id), SessionAdmissionService.drain!
  end

  test "the forecast lists the waiting sessions in the order the drain starts them" do
    [ @low, @normal, @high ].each { |project| enqueue(project) }
    predicted = SessionAdmissionForecast.new(@company.id).waiting.map(&:admission)

    assert_equal predicted, predicted.size.times.map { next_grant }
  end
end
