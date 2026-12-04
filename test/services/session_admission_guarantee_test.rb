# frozen_string_literal: true

require "test_helper"

# A project's guarantee and its maximum, apart (docs/design/worker-priorities.md
# §4.1, use cases UC-1.x).
class SessionAdmissionGuaranteeTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @sdlc = create(:project, owner: @user, company: @company, name: "SDLC")
    @marketing = create(:project, owner: @user, company: @company, name: "Marketing")
  end

  def saas! = Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))

  def enqueue(project)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: project))
  end

  def running(project)
    SessionAdmission.occupied.joins(:session_admission_pool)
                    .where(session_admission_pools: { key: "project:#{project.id}" }).count
  end

  test "UC-1.1: where we host, one project with nothing set can use every worker the company bought" do
    saas!
    with_company_limit(@company, 8, project: 4)
    10.times { enqueue(@sdlc) }

    assert_equal 8, SessionAdmissionService.drain!.size
  end

  test "UC-1.2: a guaranteed project runs above its guarantee while the shared workers are free" do
    saas!
    with_company_limit(@company, 4)
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: nil, guaranteed_sessions: 2)
    6.times { enqueue(@sdlc) }

    assert_equal 4, SessionAdmissionService.drain!.size
  end

  test "UC-1.3: an idle guarantee is kept for its project, which starts at once when it asks" do
    saas!
    with_company_limit(@company, 4)
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: nil, guaranteed_sessions: 2)
    6.times { enqueue(@marketing) }

    assert_equal 2, SessionAdmissionService.drain!.size, "4 less the 2 kept for SDLC"

    mine = enqueue(@sdlc)

    assert_equal [ mine.id ], SessionAdmissionService.drain!
    assert_equal 2, running(@marketing)
  end

  test "UC-1.4: a project's maximum caps it even while workers are free, and takes nothing from the others" do
    saas!
    with_company_limit(@company, 4)
    SessionConcurrencyLimit.set!(scope: @marketing, max_sessions: 1, guaranteed_sessions: nil)
    3.times { enqueue(@marketing) }
    3.times { enqueue(@sdlc) }

    SessionAdmissionService.drain!

    assert_equal 1, running(@marketing)
    assert_equal 3, running(@sdlc)
  end

  test "a guaranteed project above its guarantee competes for the shared workers" do
    saas!
    with_company_limit(@company, 4)
    SessionConcurrencyLimit.set!(scope: @sdlc, max_sessions: nil, guaranteed_sessions: 1)
    sdlc = 3.times.map { enqueue(@sdlc) }
    marketing = 3.times.map { enqueue(@marketing) }

    granted = SessionAdmissionService.drain!

    assert_equal 4, granted.size
    assert_equal sdlc.map(&:id), granted & sdlc.map(&:id), "SDLC's own 1, then 2 shared in the order they joined"
    assert_equal [ marketing.first.id ], granted & marketing.map(&:id)
  end

  test "UC-1.8: outside SaaS a project with nothing set keeps the deployment default" do
    with_company_limit(@company, 8, project: 4)
    10.times { enqueue(@sdlc) }

    assert_equal 4, SessionAdmissionService.drain!.size
  end

  test "UC-1.9: a company without a limit keeps the deployment default per project" do
    saas!
    with_scope_defaults(project: 4)
    10.times { enqueue(@sdlc) }

    assert_equal 4, SessionAdmissionService.drain!.size
  end
end
