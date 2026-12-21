# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::SettingsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    sign_in_as(@user)
  end

  test "show renders settings page" do
    get company_project_settings_path(@project)
    assert_inertia_page "Projects/Settings/SettingsPage"
  end

  test "show passes the project's task fields in their order" do
    @project.board_fields.create!(label: "Stage", field_type: "enum", options: %w[pilot live])
    @project.board_fields.create!(label: "Start date", field_type: "date")

    get company_project_settings_path(@project)

    assert_equal [ %w[stage enum], %w[start_date date] ],
                 inertia.props[:boardFields].map { |field| field.values_at("key", "fieldType") }
    assert_equal %w[pilot live], inertia.props[:boardFields].first["options"]
  end

  test "update redirects on success" do
    patch company_project_settings_path(@project), params: {
      project: { name: "Renamed Project" }
    }
    assert_response :redirect
  end

  # == visibility (docs/design/project-visibility.md) ==

  test "the project's owner changes who sees it, and the page says they may" do
    get company_project_settings_path(@project)
    assert_inertia_props do |props|
      assert_equal "company_admins", props[:project][:visibility]
      assert props[:project][:canChangeVisibility]
    end

    patch company_project_settings_path(@project), params: { project: { visibility: "private" } }

    assert_response :redirect
    assert @project.reload.visibility_private?
  end

  test "a company admin who does not own the project cannot change who sees it" do
    owner = create(:user, :employee, :onboarding_completed, company: @company)
    project = create(:project, company: @company, owner: owner)

    get company_project_settings_path(project)
    assert_inertia_props { |props| assert_equal false, props[:project][:canChangeVisibility] } # rubocop:disable Minitest/RefuteFalse

    patch company_project_settings_path(project), params: { project: { name: "Renamed", visibility: "company_owners" } }

    assert_equal [ "company_admins", project.name ], project.reload.values_at(:visibility, :name).map(&:to_s)
    assert_match(/Only the project's owner/, Array(session["inertia_errors"][:visibility]).to_sentence)
  end

  test "a project with members is not made private" do
    @project.add_collaborator(create(:user, :employee, company: @company))

    patch company_project_settings_path(@project), params: { project: { visibility: "private" } }

    assert_equal "company_admins", @project.reload.visibility
    assert_match(/Remove them first/, Array(session["inertia_errors"][:visibility]).to_sentence)
  end

  test "once private, the project is out of reach of the company's admins" do
    owner = create(:user, :employee, :onboarding_completed, company: @company)
    project = create(:project, company: @company, owner: owner, visibility: "private")

    get company_project_settings_path(project)

    assert_response :not_found
  end

  # == session concurrency ==

  def limit_for(project) = SessionConcurrencyLimit.find_by(scope_type: "Project", scope_id: project.id)

  test "a company admin sets the project's session limit from its own settings" do
    patch company_project_settings_path(@project), params: {
      project: { name: @project.name }, concurrency: "6"
    }

    assert_response :redirect
    assert_equal [ 6, 6 ], limit_for(@project).values_at(:guaranteed_sessions, :max_sessions),
                 "one number is still a reservation and a cap"
  end

  test "clearing the field puts the project back on the installation default" do
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 6)

    patch company_project_settings_path(@project), params: {
      project: { name: @project.name }, concurrency: ""
    }

    assert_nil limit_for(@project), "an empty limit is no reservation, not a reservation of nothing"
  end

  test "a limit past what the company has left is refused and says what is left" do
    with_company_limit(@company, 10)
    other = create(:project, company: @company, owner: @user)
    SessionConcurrencyLimit.set!(scope: other, max_sessions: 7)

    patch company_project_settings_path(@project), params: {
      project: { name: @project.name }, concurrency: "5"
    }

    assert_nil limit_for(@project)
    error = Array(session["inertia_errors"][:concurrency]).to_sentence
    assert_match(/company's 10 workers/, error)
    assert_match(/7 of 10/, error)
    assert_match(/at most 3/, error)
  end

  # "Settings were not saved" has to be true of all of them, or the person is
  # left guessing which half landed.
  test "a refused limit rolls back the rest of the save" do
    with_company_limit(@company, 2)
    other = create(:project, company: @company, owner: @user)
    SessionConcurrencyLimit.set!(scope: other, max_sessions: 2)

    patch company_project_settings_path(@project), params: {
      project: { name: "Renamed Project" }, concurrency: "2"
    }

    assert_equal @project.name, @project.reload.name, "the name must not survive a refused save"
  end

  # The trial runs one worker for the whole company, so a project has nothing to
  # reserve until the company pays.
  test "a project of a company on the free trial cannot reserve workers" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    @company.update!(billing_state: "trialing")

    patch company_project_settings_path(@project), params: {
      project: { name: @project.name }, concurrency: "3"
    }

    assert_nil limit_for(@project)
    assert_match(/free trial runs one worker/, Array(session["inertia_errors"][:concurrency]).to_sentence)

    get company_project_settings_path(@project)
    assert_inertia_props do |props|
      assert_not props[:concurrency][:canManage]
      assert_equal 1, props[:concurrency][:trialWorkers]
    end
  end

  test "show says when the company's reservations are paused, counting this project's own" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 8)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 6)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)

    get company_project_settings_path(@project)

    assert_inertia_props do |props|
      assert props[:concurrency][:reservationsPaused]
      assert_equal 6, props[:concurrency][:reservedByAll]
      assert_equal 4, props[:concurrency][:effectiveLimit]
    end
  end

  test "reservations that fit are not paused" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 8)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 6)

    get company_project_settings_path(@project)

    assert_inertia_props { |props| assert_not props[:concurrency][:reservationsPaused] }
  end

  test "a member who is not a company admin cannot set the limit" do
    member = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    create(:project_collaborator, project: @project, user: member)
    sign_in_as(member)

    patch company_project_settings_path(@project), params: {
      project: { name: @project.name }, concurrency: "6"
    }

    assert_nil limit_for(@project)
    assert_match(/company admin/, Array(session["inertia_errors"][:concurrency]).to_sentence)
  end

  test "a save that carries no limit at all leaves the existing one alone" do
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 6)

    patch company_project_settings_path(@project), params: { project: { name: "Renamed Project" } }

    assert_equal 6, limit_for(@project).max_sessions
  end

  test "interactive pages are turned on per project, and offered only on an installation with a pages domain" do
    Pages::Urls.stubs(:enabled?).returns(false)
    get company_project_settings_path(@project)
    assert_inertia_props { |props| assert_equal false, props[:project][:interactivePagesAvailable] } # rubocop:disable Minitest/RefuteFalse

    Pages::Urls.stubs(:enabled?).returns(true)
    patch company_project_settings_path(@project), params: { project: { name: @project.name, interactive_pages_enabled: "1" } }

    assert @project.reload.interactive_pages_enabled?
    get company_project_settings_path(@project)
    assert_inertia_props do |props|
      assert props[:project][:interactivePagesEnabled]
      assert props[:project][:interactivePagesAvailable]
    end
  end

  # == guaranteed and max, where we host (docs/design/worker-priorities.md §4.1) ==

  def saas! = Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))

  test "where we host, the page shows the priority, guarantee and maximum set on the Workers page" do
    saas!
    with_company_limit(@company, 8)
    @project.update!(worker_priority: :high)

    get company_project_settings_path(@project)

    assert_inertia_props do |props|
      assert props[:concurrency][:split]
      assert_equal "high", props[:concurrency][:workerPriority]
      assert_equal 8, props[:concurrency][:defaultCap], "a project with no max of its own runs up to the company's workers"
    end
  end

  # == queue order (§5) ==

  def writer
    member = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(member)
    member
  end

  test "UC-4.12: a project writer sets the queue order; a viewer sees it and cannot" do
    saas!
    viewer = create(:user, :viewer, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(viewer)

    sign_in_as(viewer)
    get company_project_settings_path(@project)
    assert_inertia_props { |props| assert_not props[:concurrency][:canSetQueueOrder] }
    patch company_project_settings_path(@project), params: { project: { queue_order: "task_priority" } }
    assert_equal "arrival", @project.reload.queue_order

    sign_in_as(writer)
    get company_project_settings_path(@project)
    assert_inertia_props { |props| assert props[:concurrency][:canSetQueueOrder] }
    patch company_project_settings_path(@project), params: { project: { queue_order: "task_priority" } }
    assert_equal "task_priority", @project.reload.queue_order
  end

  test "UC-4.9: a writer switching the order puts the sessions already waiting in the new order" do
    saas!
    @project.update!(queue_order: :arrival)
    with_company_limit(@company, 1)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: @project))
    SessionAdmissionService.drain!
    column = create(:board_column, board: create(:board, project: @project))
    tasks = [ 2.days.ago, 3.days.ago ].map { |at| create(:board_task, board_column: column, created_at: at) }
    newer, older = tasks.map do |task|
      session = create(:terminal_session, user: @user, project: @project, session_type: "workflow_step")
      create(:step_run, workflow_run: create(:workflow_run, project: @project, user: @user, board_task: task), terminal_session: session)
      SessionAdmissionService.enqueue!(session)
    end
    sign_in_as(writer)

    patch company_project_settings_path(@project), params: { project: { queue_order: "oldest_work" } }

    SessionAdmissionService.release!(SessionAdmission.occupied.sole)
    assert_equal [ older.id ], SessionAdmissionService.drain!
    assert_nil newer.reload.admitted_at
  end

  test "outside SaaS the queue order is not offered and a sent one is ignored" do
    patch company_project_settings_path(@project), params: { project: { queue_order: "task_priority" } }

    assert_equal "arrival", @project.reload.queue_order
  end

  test "outside SaaS the page keeps one number" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::AWS_MARKETPLACE))
    get company_project_settings_path(@project)

    assert_inertia_props do |props|
      assert_not props[:concurrency][:split]
      assert props[:concurrency][:billed]
    end
  end

  # Nobody sells its workers, and a project there has no limit unless an operator set one.
  test "a self-hosted project shows no worker number and no default cap" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))
    Settings.stubs(:session_admission).returns(Hashie::Mash.new(project_default: nil))
    get company_project_settings_path(@project)

    assert_inertia_props do |props|
      assert_not props[:concurrency][:billed]
      assert_nil props[:concurrency][:defaultCap]
    end
  end

  # == task budgets ==

  test "show carries the project's default task budget" do
    create(:task_budget_default, project: @project, time_budget: 1800, runs_budget: 3)

    get company_project_settings_path(@project)

    assert_inertia_props do |props|
      row = props[:taskBudgetDefaults].sole
      assert_equal [ nil, 1800, 3 ], [ row[:workflowId], row[:timeBudget], row[:runsBudget] ]
    end
  end

  test "update saves the default task budget with the rest of the settings" do
    patch company_project_settings_path(@project), as: :json,
                                                    params: { project: { name: "Budgeted" },
                                                              task_budget_default: { time_budget: 600, cost_budget: nil, tokens_budget: nil, runs_budget: 2 } }

    assert_response :redirect
    assert_equal "Budgeted", @project.reload.name
    default = @project.task_budget_defaults.find_by!(workflow_id: nil)
    assert_equal [ 600, 2 ], [ default.time_budget, default.runs_budget ]
  end

  test "update saves the default task budget alone" do
    patch company_project_settings_path(@project), as: :json,
                                                    params: { task_budget_default: { time_budget: 90, cost_budget: nil, tokens_budget: nil, runs_budget: nil } }

    assert_response :redirect
    assert_equal 90, @project.task_budget_defaults.find_by!(workflow_id: nil).time_budget
  end

  test "a budget that is refused leaves the other settings unsaved" do
    patch company_project_settings_path(@project), as: :json,
                                                    params: { project: { name: "Budgeted" },
                                                              task_budget_default: { time_budget: "soon", cost_budget: nil, tokens_budget: nil, runs_budget: nil } }

    assert_not_equal "Budgeted", @project.reload.name
    assert_equal 0, @project.task_budget_defaults.count
    assert_predicate session["inertia_errors"][:task_budgets], :present?
  end
end
