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
    assert_equal [ { "key" => "DEF", "name" => "Default", "tasksCount" => 1 } ], inertia.props[:boards]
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

  test "a board opens by its key, in any case" do
    create(:board, project: @project, name: "Dev", key: "DEV")
    create(:board, project: @project, name: "QA", key: "QA")

    get company_project_board_by_key_path(@project, "qa")

    assert_equal "QA", inertia.props[:board]["key"]
    assert_equal [ [ "DEV", 0 ], [ "QA", 0 ] ], inertia.props[:boards].map { |b| b.values_at("key", "tasksCount") }
  end

  test "an unknown key opens the last opened board and says so" do
    create(:board, project: @project, name: "Dev", key: "DEV")
    design = create(:board, project: @project, name: "Design", key: "DES")
    BoardVisit.record!(@user, design)

    get company_project_board_by_key_path(@project, "OPS")

    assert_redirected_to company_project_board_by_key_path(@project, "DES")
    assert_equal "There is no board OPS in this project. Opened Design.", flash[:info]
  end

  test "the key of a deleted board names who deleted it" do
    dev = create(:board, project: @project, name: "Dev", key: "DEV")
    create(:board, project: @project, name: "QA", key: "QA")
    Boards::Destroy.new(dev, actor: @user).call

    get company_project_board_by_key_path(@project, "DEV")

    assert_redirected_to company_project_board_path(@project)
    assert_equal "#{@user.name} deleted Dev. Its columns and tasks are still in the project.", flash[:info]
  end

  test "the page lists the project's columns with their boards and counts" do
    dev = create(:board, project: @project, name: "Dev", key: "DEV")
    backlog = create(:board_column, board: dev, name: "Backlog")
    icebox = create(:board_column, project: @project, name: "Icebox")
    create(:board_task, board_column: icebox)

    get company_project_board_path(@project)

    assert_equal [ [ backlog.id, 0, [ "DEV" ] ], [ icebox.id, 1, [] ] ],
                 inertia.props[:projectColumns].map { |c| [ c["id"], c["tasksCount"], c["boards"].pluck("key") ] }
  end

  test "a task opened on a board that does not hold its column moves to one that does" do
    dev = create(:board, project: @project, name: "Dev", key: "DEV")
    qa = create(:board, project: @project, name: "QA", key: "QA")
    create(:board_column, board: dev, name: "Backlog")
    testing = create(:board_column, board: qa, name: "Testing")
    task = create(:board_task, board_column: testing)
    icebox_task = create(:board_task, board_column: create(:board_column, project: @project, name: "Icebox"))

    get company_project_board_by_key_path(@project, "DEV", n: task.number)
    assert_redirected_to company_project_board_by_key_path(@project, "QA", n: task.number)

    get company_project_board_by_key_path(@project, "DEV", n: icebox_task.number)
    assert_redirected_to company_project_task_path(@project, icebox_task.number)
  end

  test "the drawer gets the task's boards, its journey and every column grouped by board" do
    dev = create(:board, project: @project, name: "Dev", key: "DEV")
    qa = create(:board, project: @project, name: "QA", key: "QA")
    backlog = create(:board_column, board: dev, name: "Backlog")
    ready = create(:board_column, board: dev, name: "Ready for QA")
    qa.place!(ready)
    testing = create(:board_column, board: qa, name: "Testing")
    icebox = create(:board_column, project: @project, name: "Icebox")
    task = create(:board_task, board_column: ready)

    get company_project_board_by_key_path(@project, "QA", n: task.number)

    assert_equal %w[DEV QA], inertia.props[:selectedTask]["columnBoards"].pluck("key")
    assert_equal [ [ "QA", [ ready.id, testing.id ] ], [ "DEV", [ backlog.id ] ], [ nil, [ icebox.id ] ] ],
                 inertia.props[:columnsByBoard].map { |g| [ g["board"]&.dig("key"), g["columns"].pluck("id") ] }
    assert_equal [ "Ready for QA" ], inertia.props[:taskJourney].map { |step| step["column"]["name"] }
  end

  test "a column offered on another board says whether entering it starts a run" do
    dev = create(:board, project: @project, name: "Dev", key: "DEV")
    qa = create(:board, project: @project, name: "QA", key: "QA")
    create(:board_column, board: dev, name: "Backlog")
    testing = create(:board_column, board: qa, name: "Testing")
    ColumnWorkflowBinding.create!(board_column: testing, workflow: create(:workflow, scope: @project),
                                  trigger_mode: :auto, cooldown_seconds: 0)

    get company_project_board_by_key_path(@project, "DEV")

    assert_equal [ [ "Backlog", nil ], [ "Testing", "auto" ] ],
                 inertia.props[:columnsByBoard].flat_map { |g| g["columns"].map { |c| c.values_at("name", "triggerMode") } }
  end

  test "a partial reload keeps open a task just moved off the board, where a visit opens it on its own board" do
    dev = create(:board, project: @project, name: "Dev", key: "DEV")
    qa = create(:board, project: @project, name: "QA", key: "QA")
    create(:board_column, board: dev, name: "Backlog")
    task = create(:board_task, board_column: create(:board_column, board: qa, name: "Testing"))

    get company_project_board_by_key_path(@project, "DEV", n: task.number),
        headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/Board/BoardPage",
                   "X-Inertia-Partial-Data" => "selected_task,task_journey" }

    assert_response :success
    assert_equal %w[QA], inertia.props[:selectedTask]["columnBoards"].pluck("key")

    get company_project_board_by_key_path(@project, "DEV", n: task.number)
    assert_redirected_to company_project_board_by_key_path(@project, "QA", n: task.number)
  end
end
