# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::TasksRenderTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @board = create(:board, project: @project)
    @column = create(:board_column, board: @board, name: "Backlog")
    Bullet.enable = false
    sign_in_as(@user)
  end

  teardown { Bullet.enable = true }

  test "the Tasks list gets the project's boards, columns with their boards and saved views" do
    icebox = create(:board_column, project: @project, name: "Icebox")
    BoardViewPreset.create!(project: @project, user: @user, name: "Mine", filters: { "assignee_id" => @user.id })

    get company_project_tasks_path(@project)

    assert_inertia_page "Projects/Tasks/TasksListPage"
    assert_equal [ @board.key ], inertia.props[:boards].pluck("key")
    assert_equal [ [ @column.id, [ @board.key ] ], [ icebox.id, [] ] ],
                 inertia.props[:projectColumns].map { |c| [ c["id"], c["boards"].pluck("key") ] }
    assert_equal [ "Mine" ], inertia.props[:viewPresets].pluck("name")
  end

  test "show renders the task page for the task with that board number" do
    other = create(:board_task, board: @board, board_column: @column, title: "Not this one")
    task = create(:board_task, board: @board, board_column: @column, title: "Ship the task page", tags: %w[ui])
    create(:task_comment, board_task: task, author: @user, body: "Looks good")
    assert_not_equal other.number, task.number

    get company_project_task_path(@project, task.number)

    assert_response :success
    assert_inertia_page "Projects/Board/TaskPage"
    props = inertia.props
    assert_equal task.id, props[:selectedTask][:id]
    assert_equal "Ship the task page", props[:selectedTask][:title]
    assert_equal [ "Looks good" ], props[:taskComments].pluck(:body)
    assert_equal [ "Backlog" ], props[:columns].pluck(:name)
    assert_equal [ @board.key ], props[:boards].pluck("key")
    assert_equal %w[ui], props[:boardTags]
    assert_equal @user.id, props[:currentUserId]
  end

  # The tests above assert what the page shows; this one its queries, so Bullet is on.
  test "the task page, and a partial reload of its comments, load nothing they do not read" do
    Bullet.enable = true
    task = create(:board_task, board: @board, board_column: @column, assignee: @user, task_type: "epic")
    create(:board_task, board: @board, board_column: @column, parent_task: task)
    start = create(:task_comment, board_task: task, author: @user)
    create(:task_comment, board_task: task, author: @user, parent: start)
    create_list(:task_asset, 2, board_task: task)

    get company_project_task_path(@project, task.number)

    assert_response :success
    assert_equal [ 2, 2, 1 ], inertia.props[:selectedTask].values_at(:commentsCount, :assetsCount, :childrenCount)

    get company_project_task_path(@project, task.number),
        headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/Board/TaskPage",
                   "X-Inertia-Partial-Data" => "task_comments,task_activities" }

    assert_response :success
  end

  test "show opens an archived task" do
    task = create(:board_task, board: @board, board_column: @column, archived_at: Time.current)

    get company_project_task_path(@project, task.number)

    assert_response :success
    assert_equal task.id, inertia.props[:selectedTask][:id]
  end

  test "a number no task on the board has is not found" do
    get company_project_task_path(@project, 999)

    assert_response :not_found
  end

  test "a project without a board has no task pages" do
    project = create(:project, company: @company, owner: @user)

    get company_project_task_path(project, 1)

    assert_response :not_found
  end
end
