# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::BoardsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    sign_in_as(@user)
  end

  test "show renders empty board page when no board" do
    get company_project_board_path(@project)
    assert_inertia_page "Projects/Board/BoardPage"
  end

  test "show renders board page with board" do
    board = create(:board, project: @project)
    create(:board_column, board: board)

    get company_project_board_path(@project)
    assert_inertia_page "Projects/Board/BoardPage"
  end

  test "the board's people leave out an invitee who has not accepted yet" do
    create(:board, project: @project)
    collaborator = create(:user, :employee, company: @company)
    invitee = create(:user, :employee, company: @company, membership_state: "invited")
    [ collaborator, invitee ].each { |user| @project.add_collaborator(user) }

    get company_project_board_path(@project)

    ids = inertia.props[:members].pluck(:id)
    assert_equal [ @user.id, collaborator.id ].sort, ids.sort
  end

  test "UC-2.7: where we host, a card whose run waits for a worker says why and where it stands" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    with_company_limit(@company, 1)
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @user, project: @project))
    run = create(:workflow_run, project: @project, user: @user, board_task: task)
    session = create(:terminal_session, user: @user, project: @project)
    create(:step_run, workflow_run: run, terminal_session: session)
    SessionAdmissionService.enqueue!(session)
    SessionAdmissionService.drain!

    get company_project_board_path(@project)

    card = inertia.props[:tasks].find { |t| t["id"] == task.id }
    assert_equal({ "cause" => "company_full", "position" => 1, "workers" => 1, "projectMax" => 1 },
                 card["recentWorkflowRuns"].sole["wait"])
  end

  test "show renders board page with selected task" do
    board = create(:board, project: @project)
    col = create(:board_column, board: board)
    task = create(:board_task, board: board, board_column: col)

    get company_project_board_path(@project, n: task.number)
    assert_inertia_page "Projects/Board/BoardPage"
  end

  test "the board's fields reach the page, a task's values keep their keys, and its activity names them by label" do
    board = create(:board, project: @project)
    col = create(:board_column, board: board)
    @project.board_fields.create!(label: "Start date", field_type: "date")
    task = create(:board_task, board: board, board_column: col)
    TaskService.update(task: task, params: { fields: { "start_date" => "2026-12-19" } }, actor: @user)
    TaskService.update(task: task, params: { fields: { "start_date" => "2026-12-20" } }, actor: @user)

    get company_project_board_path(@project, n: task.number)

    assert_equal [ { "key" => "start_date", "fieldType" => "date" } ],
                 inertia.props[:boardFields].map { |field| field.slice("key", "fieldType") }
    assert_equal({ "start_date" => "2026-12-20" }, inertia.props[:selectedTask]["fields"])
    assert_equal({ "start_date" => "2026-12-20" }, inertia.props[:tasks].first["fields"])
    assert_equal [ [ "Start date" ], [ "Start date" ] ],
                 inertia.props[:taskActivities].map { |activity| activity["changedFields"] }
  end

  # The `?n=` param is the number the card shows, which restarts on every board —
  # so it must not be read as the global id of some other task.
  test "show opens the task by its board number, not by id" do
    other_board = create(:board, project: create(:project, company: @company, owner: @user))
    other_column = create(:board_column, board: other_board)
    create_list(:board_task, 3, board: other_board, board_column: other_column)
    board = create(:board, project: @project)
    col = create(:board_column, board: board)
    create(:board_task, board: board, board_column: col)
    second = create(:board_task, board: board, board_column: col, title: "Second on this board")

    get company_project_board_path(@project, n: 2)

    assert_inertia_props do |props|
      props[:selectedTask][:id] == second.id && props[:selectedTask][:number] == 2
    end
  end

  test "a link from before board numbering, ?task=<id>, redirects to that task's ?n=<number>" do
    other_board = create(:board, project: create(:project, company: @company, owner: @user))
    other_column = create(:board_column, board: other_board)
    create_list(:board_task, 3, board: other_board, board_column: other_column)
    board = create(:board, project: @project)
    col = create(:board_column, board: board)
    task = create(:board_task, board: board, board_column: col)
    assert_not_equal task.id, task.number

    get company_project_board_path(@project, task: task.id)

    assert_redirected_to company_project_board_path(@project, n: task.number)
  end

  test "?task=<id> of a task on another board opens nothing and does not redirect" do
    other_board = create(:board, project: create(:project, company: @company, owner: @user))
    foreign = create(:board_task, board: other_board, board_column: create(:board_column, board: other_board))
    board = create(:board, project: @project)
    create(:board_task, board: board, board_column: create(:board_column, board: board))

    get company_project_board_path(@project, task: foreign.id)

    assert_response :success
    assert_inertia_props { |props| props[:selectedTask].nil? }
  end

  test "show excludes archived tasks from the default board load" do
    board = create(:board, project: @project)
    col = create(:board_column, board: board)
    active = create(:board_task, board: board, board_column: col)
    archived = create(:board_task, board: board, board_column: col, archived_at: Time.current)

    get company_project_board_path(@project)
    assert_inertia_page "Projects/Board/BoardPage"

    assert_inertia_props do |props|
      ids = props[:tasks].map { |t| t[:id] }
      ids.include?(active.id) && ids.exclude?(archived.id)
    end
  end

  test "show names the selected task's parent epic even when the epic is archived" do
    board = create(:board, project: @project)
    col = create(:board_column, board: board)
    epic = create(:board_task, board: board, board_column: col, task_type: :epic,
      title: "Checkout revamp", archived_at: Time.current)
    task = create(:board_task, board: board, board_column: col, parent_task: epic)

    get company_project_board_path(@project, n: task.number)
    assert_inertia_page "Projects/Board/BoardPage"

    # The archived epic is absent from the board's task list, so the detail payload has to
    # carry its title — otherwise the task view cannot show which epic the task belongs to.
    assert_inertia_props do |props|
      props[:tasks].map { |t| t[:id] }.exclude?(epic.id) &&
        props[:selectedTask][:parentTaskId] == epic.id &&
        props[:selectedTask][:parentTaskTitle] == "Checkout revamp"
    end
  end

  test "show includes assets_count for each task without N+1 queries" do
    board = create(:board, project: @project)
    col = create(:board_column, board: board)
    task1 = create(:board_task, board: board, board_column: col)
    task2 = create(:board_task, board: board, board_column: col)
    create(:task_asset, board_task: task1, author: @user)
    create(:task_asset, board_task: task1, author: @user)
    create(:task_asset, board_task: task2, author: @user)

    get company_project_board_path(@project)
    assert_inertia_page "Projects/Board/BoardPage"

    assert_inertia_props do |props|
      task1_data = props[:tasks].find { |t| t[:id] == task1.id }
      task2_data = props[:tasks].find { |t| t[:id] == task2.id }
      task1_data[:assetsCount] == 2 && task2_data[:assetsCount] == 1
    end
  end

  test "the page of a one-board project shows its board, columns in board order and their tasks" do
    board = Board.create_from_columns(project: @project, columns: [ { name: "Todo" }, { name: "Doing" } ])
    todo, doing = board.ordered_columns.to_a
    task = create(:board_task, board_column: doing, title: "Write the release notes")

    get company_project_board_path(@project)

    assert_inertia_page "Projects/Board/BoardPage"
    assert_equal [ board.id, "DEF", "Default", board.lock_version ],
                 inertia.props[:board].values_at("id", "key", "name", "version")
    assert_equal [ { "key" => "DEF", "name" => "Default" } ], inertia.props[:boards]
    assert_equal [ [ todo.id, "Todo", 1 ], [ doing.id, "Doing", 2 ] ],
                 inertia.props[:columns].map { |c| c.values_at("id", "name", "position") }
    assert_equal [ [ task.id, doing.id ] ], inertia.props[:tasks].map { |t| t.values_at("id", "boardColumnId") }
    assert_equal [ board.id ], BoardVisit.where(user: @user).pluck(:board_id)
  end

  test "a project of two boards opens the board the person opened last, with only that board's tasks" do
    first = create(:board, project: @project, key: "DEF")
    ops = create(:board, project: @project, key: "OPS")
    shared = create(:board_column, board: first, name: "Shared")
    ops.place!(shared)
    only_first = create(:board_column, board: first, name: "Only first")
    shared_task = create(:board_task, board_column: shared)
    create(:board_task, board_column: only_first)
    BoardVisit.record!(@user, ops)

    get company_project_board_path(@project)

    assert_equal "OPS", inertia.props[:board]["key"]
    assert_equal [ shared.id ], inertia.props[:columns].pluck("id")
    assert_equal [ shared_task.id ], inertia.props[:tasks].pluck("id")
    assert_equal %w[DEF OPS], inertia.props[:boards].pluck("key")
  end
end
