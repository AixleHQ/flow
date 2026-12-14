# frozen_string_literal: true

require "test_helper"

class Web::Company::ProjectsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :owner, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(@user)
  end

  test "index renders projects page" do
    get company_projects_path
    assert_inertia_page "Projects/IndexPage"
  end

  test "index includes each project's owner/collaborator avatar preview" do
    collaborator = create(:user, :employee, :onboarding_completed, company: @company)
    project = create(:project, company: @company, owner: @user)
    project.add_collaborator(collaborator)

    get company_projects_path

    props_project = inertia.props[:projects].find { |p| p[:id] == project.id }
    assert_equal 2, props_project[:membersCount]
    assert_equal [ @user.id, collaborator.id ], props_project[:members].pluck(:id)
  end

  test "index marks the current user's favorites and lists them first" do
    create(:project, name: "Alpha", company: @company, owner: @user)
    zeta = create(:project, name: "Zeta", company: @company, owner: @user)
    create(:project_favorite, user: @user, project: zeta)

    get company_projects_path

    assert_equal [ "Zeta", "Alpha" ], inertia.props[:projects].pluck(:name)
    assert_equal [ true, false ], inertia.props[:projects].pluck(:favorite)
  end

  test "index favorites are per user — another member's star is not reported or ordered for this user" do
    alpha = create(:project, name: "Alpha", company: @company, owner: @user)
    create(:project, name: "Zeta", company: @company, owner: @user)
    other = create(:user, :employee, :onboarding_completed, company: @company)
    create(:project_favorite, user: other, project: alpha)

    get company_projects_path

    assert_equal [ "Alpha", "Zeta" ], inertia.props[:projects].pluck(:name)
    assert_equal [ false, false ], inertia.props[:projects].pluck(:favorite)
  end

  # The sidebar's "All Projects" list comes from the shared props, not this page,
  # so it is asserted on a page that renders no `projects` prop of its own.
  test "the sidebar project list puts the current user's favorites first" do
    create(:project, name: "Alpha", company: @company, owner: @user)
    zeta = create(:project, name: "Zeta", company: @company, owner: @user)
    create(:project_favorite, user: @user, project: zeta)

    get company_members_path

    assert_equal [ "Zeta", "Alpha" ], inertia.props[:projects].pluck(:name)
    assert_equal [ true, false ], inertia.props[:projects].pluck(:favorite)
  end

  test "a project is created private when its creator asks, and the company's other owners do not see it" do
    post company_projects_path, params: { project: { name: "Sandbox", visibility: "private" } }

    sandbox = @company.projects.find_by!(name: "Sandbox")
    assert sandbox.visibility_private?
    other_owner = create(:user, :owner, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(other_owner)

    get company_projects_path

    assert_not_includes inertia.props[:projects].pluck(:id), sandbox.id
  end

  test "create redirects on success" do
    post company_projects_path, params: { project: { name: "Test Project", description: "A test" } }
    assert_response :redirect
  end

  test "a failed create returns its errors to the page the modal was opened on" do
    project = create(:project, name: "Taken", company: @company, owner: @user)

    assert_no_difference -> { Project.count } do
      post company_projects_path, params: { project: { name: "Taken" } },
                                  headers: { "HTTP_REFERER" => company_project_overview_index_url(project) }
    end

    assert_redirected_to company_project_overview_index_url(project)
    follow_redirect!
    assert_equal [ "has already been taken" ], inertia.props.dig(:errors, :name)
  end

  test "a viewer cannot create a project" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @company, email: "client-#{SecureRandom.hex(3)}@external.com",
                                                             password: AuthHelper::TEST_PASSWORD)
    sign_in_as(viewer)

    assert_no_difference -> { Project.count } do
      post company_projects_path, params: { project: { name: "Client Project" } }
    end
    assert_equal "You are not authorized to perform this action.", flash[:alert]

    get company_projects_path
    assert inertia.props[:permissions].key?(:canWrite)
    refute inertia.props.dig(:permissions, :canWrite)
  end

  test "destroy redirects on success" do
    project = create(:project, company: @company, owner: @user)
    delete company_project_path(project)
    assert_response :redirect
  end

  # Regression for PALAD-AI-RAILS-2M: bound workflows must not 500 project destroy.
  test "destroy succeeds when a project workflow is bound to a board column" do
    project = create(:project, company: @company, owner: @user)
    board = create(:board, project: project)
    column = create(:board_column, board: board)
    workflow = create(:workflow, scope: project)
    ColumnWorkflowBinding.create!(board_column: column, workflow: workflow, trigger_mode: :manual)

    delete company_project_path(project)

    assert_response :redirect
    assert_not Project.exists?(project.id)
    assert_not Workflow.unscoped.exists?(workflow.id)
    assert_not ColumnWorkflowBinding.exists?(workflow_id: workflow.id)
  end

  test "destroy succeeds for a company admin who is not the project owner" do
    owner = create(:user, :employee, :onboarding_completed, company: @company)
    project = create(:project, company: @company, owner: owner)

    delete company_project_path(project)

    assert_response :redirect
    assert_not Project.exists?(project.id)
  end

  test "destroy succeeds for the project owner who is not an admin" do
    owner = create(:user, :employee, :onboarding_completed, company: @company,
                                                             password: AuthHelper::TEST_PASSWORD)
    project = create(:project, company: @company, owner: owner)
    sign_in_as(owner)

    delete company_project_path(project)

    assert_response :redirect
    assert_not Project.exists?(project.id)
  end

  test "destroy is denied for a collaborator who is neither owner nor admin" do
    owner = create(:user, :employee, :onboarding_completed, company: @company)
    project = create(:project, company: @company, owner: owner)
    collaborator = create(:user, :employee, :onboarding_completed, company: @company,
                                                                    password: AuthHelper::TEST_PASSWORD)
    project.add_collaborator(collaborator)
    sign_in_as(collaborator)

    delete company_project_path(project)

    # Denial UX is a 302 redirect + not-authorized alert (see docs/research design doc, DECISION 1),
    # not a literal 403. The redirect_back falls back to root_path because the test sends no Referer.
    assert_response :redirect
    assert_equal "You are not authorized to perform this action.", flash[:alert]
    assert Project.exists?(project.id)
  end

  # Two layers keep this out: the policy looks the id up inside the current
  # company, and so does the action itself, which must not lean on the policy.
  test "destroy does not reach a project of another company the person administers" do
    other_company = create(:company)
    create(:company_membership, user: @user, company: other_company, role: "admin")
    foreign = create(:project, company: other_company, owner: @user)

    delete company_project_path(foreign, company_slug: @company.slug)

    assert_equal "You are not authorized to perform this action.", flash[:alert]
    assert Project.exists?(foreign.id)
  end

  # == waiting for a worker (docs/design/worker-priorities.md §7.2) ==

  def saas! = Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))

  def enqueue(project)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: project))
  end

  test "a person in several workspaces opens one where we host without an N+1 over the others" do
    saas!
    2.times { create(:company_membership, user: @user, company: create(:company), role: "admin") }

    get company_projects_path(company_slug: @company.slug)

    assert_response :success
    assert inertia.props[:permissions][:canManageBilling]
  end

  test "UC-2.1: while nothing waits the page carries nothing about workers" do
    saas!

    get company_projects_path

    assert_nil inertia.props[:waiting]
  end

  test "UC-2.2: waiting sessions are counted, with the longest wait and each project's share" do
    saas!
    with_company_limit(@company, 1)
    marketing = create(:project, company: @company, owner: @user)
    sdlc = create(:project, company: @company, owner: @user)
    travel_to(50.minutes.ago) { enqueue(sdlc) }
    longest = travel_to(42.minutes.ago) { enqueue(marketing) }
    2.times { enqueue(marketing) }
    SessionAdmissionService.drain!

    get company_projects_path

    waiting = inertia.props[:waiting]
    assert_equal 3, waiting[:count], "the session that has the worker is not waiting"
    assert_equal longest.created_at.iso8601, waiting[:oldestSince]
    assert_equal [ { "projectId" => marketing.id, "count" => 3 } ], waiting[:projects]
  end

  test "UC-2.2: with several projects waiting, the longest wait is the oldest of all of them" do
    saas!
    with_company_limit(@company, 1)
    marketing = create(:project, company: @company, owner: @user)
    sdlc = create(:project, company: @company, owner: @user)
    travel_to(50.minutes.ago) { enqueue(marketing) }
    longest = travel_to(42.minutes.ago) { enqueue(sdlc) }
    travel_to(30.minutes.ago) { enqueue(marketing) }
    enqueue(marketing)
    SessionAdmissionService.drain!

    get company_projects_path

    waiting = inertia.props[:waiting]
    assert_equal 3, waiting[:count]
    assert_equal longest.created_at.iso8601, waiting[:oldestSince]
    assert_equal [ { "projectId" => marketing.id, "count" => 2 }, { "projectId" => sdlc.id, "count" => 1 } ],
                 waiting[:projects].sort_by { |row| row["projectId"] }
  end

  # == the prompt to add workers (§8) ==

  def wait_for_workers(minutes)
    saas!
    with_company_limit(@company, 1)
    project = create(:project, company: @company, owner: @user)
    enqueue(project)
    SessionAdmissionService.drain!
    travel_to(minutes.minutes.ago) { enqueue(project) }
  end

  test "UC-5.1: once every worker has been busy 5 minutes, the waiting line suggests adding one" do
    wait_for_workers(6)

    get company_projects_path

    assert_equal({ "kind" => "card", "listingUrl" => nil }, inertia.props[:waiting][:addWorkers])
  end

  test "UC-5.2: a shorter wait suggests nothing" do
    wait_for_workers(3)

    get company_projects_path

    assert_nil inertia.props[:waiting][:addWorkers]
  end

  test "UC-2.11: outside SaaS the page carries nothing about workers" do
    with_company_limit(@company, 1)
    2.times { enqueue(create(:project, company: @company, owner: @user)) }

    get company_projects_path

    assert_nil inertia.props[:waiting]
  end
end
