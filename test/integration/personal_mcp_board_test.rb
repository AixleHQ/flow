# frozen_string_literal: true

require "test_helper"

# Personal MCP board tools: session-less, user-token, project-scoped through
# the same board policies the UI uses.
class PersonalMCPBoardTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    @board = create(:board, project: @project)
    @todo = create(:board_column, board: @board, name: "To Do", position: 1)
    @done = create(:board_column, board: @board, name: "Done", position: 2)
    @task = create(:board_task, board: @board, board_column: @todo, title: "First task")
    @token = @user.regenerate_mcp_token!
  end

  def call_tool(name, args = {}, token: @token)
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call",
                   params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json",
                    "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{token}" }
    response.parsed_body
  end

  def payload(body)
    JSON.parse(body.dig("result", "content").first["text"])
  end

  def tool_error?(body) = body.dig("result", "isError")

  def error_text(body) = body.dig("result", "content").map { |c| c["text"] }.join(" ").delete_prefix("Error (exit 1): ")

  # A second board on @project, holding a column of its own and @done.
  def second_board
    @second_board ||= create(:board, project: @project, name: "Ops", key: "OPS").tap do |ops|
      @ops_column = create(:board_column, board: ops, name: "Triage", position: 1)
      ops.place!(@done)
    end
  end

  def listed_titles(**args)
    payload(call_tool("list_board_tasks", { project_id: @project.id, **args }))["tasks"].map { |t| t["title"] }
  end

  # A task on a board in a company @user has nothing to do with.
  def foreign_task
    owner = create(:user, :with_company)
    project = create(:project, company: owner.companies.first, owner: owner)
    board = create(:board, project: project)
    column = create(:board_column, board: board, name: "To Do", position: 1)
    create(:board_task, board: board, board_column: column, title: "Not yours", assignee: owner)
  end

  test "list_board_columns returns the project's columns" do
    cols = payload(call_tool("list_board_columns", { project_id: @project.id }))["columns"]
    assert_equal %w[To\ Do Done], cols.map { |c| c["name"] }
    assert_equal [ [ 1, [ @board.key ] ], [ 2, [ @board.key ] ] ], cols.map { |c| c.values_at("position", "boards") }
  end

  test "list_board_columns lists one board in its order, or the whole project in project order" do
    second_board

    whole = payload(call_tool("list_board_columns", { project_id: @project.id }))
    ops = payload(call_tool("list_board_columns", { project_id: @project.id, board: "ops" }))

    assert_equal [ [ "To Do", nil, [ @board.key ] ], [ "Done", nil, [ @board.key, "OPS" ] ], [ "Triage", nil, [ "OPS" ] ] ],
                 whole["columns"].map { |c| c.values_at("name", "position", "boards") }
    assert_equal [ [ "Triage", 1 ], [ "Done", 2 ] ], ops["columns"].map { |c| c.values_at("name", "position") }
    assert_equal "OPS", ops["board"]
    unknown = call_tool("list_board_columns", { project_id: @project.id, board: "NOPE" })
    assert tool_error?(unknown)
    assert_match(/no board NOPE: this project has/, error_text(unknown))
  end

  test "a project without a board says how to make one" do
    fresh = create(:project, company: @company, owner: @user)

    body = call_tool("list_board_tasks", { project_id: fresh.id })

    assert tool_error?(body)
    assert_equal Boards::NoBoard.new.message, error_text(body)
  end

  test "board fields are defined over MCP, and tasks are written and filtered by them" do
    stage = payload(call_tool("create_board_field", { project_id: @project.id, label: "Stage", field_type: "enum",
                                                      options: %w[pilot live] }))
    assert_equal [ "stage", "enum" ], stage.values_at("key", "field_type")
    call_tool("create_board_field", { project_id: @project.id, label: "Start date", field_type: "date",
                                      description: "When the work starts" })
    assert_equal %w[stage start_date],
                 payload(call_tool("list_board_fields", { project_id: @project.id }))["fields"].pluck("key")

    created = payload(call_tool("create_board_task", { project_id: @project.id, column_id: @todo.id, title: "Pilot",
                                                       fields: { stage: "pilot", start_date: "2026-12-20" } }))
    assert_equal({ "stage" => "pilot", "start_date" => "2026-12-20" }, created["fields"])
    call_tool("update_board_task", { project_id: @project.id, task_number: @task.number,
                                     fields: { start_date: "2027-01-05" } })
    refused = call_tool("update_board_task", { project_id: @project.id, task_number: @task.number,
                                               fields: { start_date: "next week" } })
    assert tool_error?(refused)

    assert_equal [ "Pilot" ], listed_titles(fields: { start_date: { lte: "2026-12-31" } })
    assert_equal [ "First task", "Pilot" ], listed_titles(fields: { start_date: { empty: false } }).sort
    assert_equal [ "Pilot" ], listed_titles(fields: { stage: "pilot" })
    injected = call_tool("list_board_tasks", { project_id: @project.id, fields: { "stage' OR '1'='1" => "pilot" } })
    assert tool_error?(injected)
    assert_match(/Unknown field/, injected.dig("result", "content").map { |c| c["text"] }.join(" "))

    call_tool("update_board_field", { project_id: @project.id, field_id: stage["id"], options: %w[live] })
    deleted = payload(call_tool("delete_board_field", { project_id: @project.id, field_id: stage["id"] }))
    assert_equal 0, deleted["cleared_task_values"]
    assert_equal({ "start_date" => "2026-12-20" },
                 payload(call_tool("get_board_task", { project_id: @project.id, task_number: created["number"] }))["fields"])
  end

  test "list_board_tasks lists tasks and filters by column" do
    all = payload(call_tool("list_board_tasks", { project_id: @project.id }))["tasks"]
    assert_includes all.map { |t| t["title"] }, "First task"

    filtered = payload(call_tool("list_board_tasks", { project_id: @project.id, column_id: @done.id }))["tasks"]
    assert_empty filtered
  end

  test "list_board_tasks leaves archived tasks out unless include_archived is set" do
    archived = create(:board_task, board: @board, board_column: @todo,
                      title: "Archived task", archived_at: Time.current)

    assert_equal [ "First task" ], listed_titles
    assert_equal [ "First task" ], listed_titles(include_archived: false)

    rows = payload(call_tool("list_board_tasks", { project_id: @project.id, include_archived: true }))["tasks"]
    assert_equal({ "First task" => false, archived.title => true },
                 rows.to_h { |t| [ t["title"], t["archived"] ] })
  end

  test "list_board_tasks pages the board and reports the unpaginated total" do
    second = create(:board_task, board: @board, board_column: @todo, title: "Second task")
    create(:board_task, board: @board, board_column: @done, title: "Third task")

    first_page = payload(call_tool("list_board_tasks", { project_id: @project.id, limit: 2 }))
    assert_equal [ "First task", second.title ], first_page["tasks"].map { |t| t["title"] }
    assert_equal 3, first_page["total"]
    assert_equal 2, first_page["limit"]
    assert first_page["has_more"]

    last_page = payload(call_tool("list_board_tasks", { project_id: @project.id, limit: 2, offset: 2 }))
    assert_equal [ "Third task" ], last_page["tasks"].map { |t| t["title"] }
    assert_equal false, last_page["has_more"] # rubocop:disable Minitest/RefuteFalse
  end

  test "list_board_tasks narrows to one board, and lists the whole project without one" do
    second_board
    done_task = create(:board_task, board_column: @done, title: "Shared task")
    triage_task = create(:board_task, board_column: @ops_column, title: "Ops task")

    whole = payload(call_tool("list_board_tasks", { project_id: @project.id }))
    ops = payload(call_tool("list_board_tasks", { project_id: @project.id, board: "OPS" }))

    assert_equal [ "First task", done_task.title, triage_task.title ], whole["tasks"].pluck("title")
    assert_equal [ [ @board.key ], [ @board.key, "OPS" ], [ "OPS" ] ], whole["tasks"].pluck("boards")
    assert_equal [ triage_task.title, done_task.title ], ops["tasks"].pluck("title")
    assert_equal [ 2, "OPS" ], ops.values_at("total", "board")
  end

  test "list_board_tasks rows carry no description" do
    @task.update!(description: "a long brief nobody asked for")

    row = payload(call_tool("list_board_tasks", { project_id: @project.id }))["tasks"].first

    assert_not row.key?("description")
    assert_equal "To Do", row["column"]
  end

  test "get_board_task returns full detail with snake_case keys" do
    task = payload(call_tool("get_board_task", { project_id: @project.id, task_id: @task.id }))
    assert_equal "First task", task["title"]
    # The resource camelizes for the frontend; a tool payload must not.
    assert_equal @todo.id, task["board_column_id"]
    assert task.key?("comments_count")
    assert_empty task.keys.grep(/[A-Z]/)
  end

  test "get_board_task finds a task by its board number, which is not its id" do
    foreign_task
    second = create(:board_task, board: @board, board_column: @todo, title: "Second task")
    assert_not_equal second.id, second.number

    task = payload(call_tool("get_board_task", { project_id: @project.id, task_number: second.number }))

    assert_equal [ second.id, "Second task" ], task.values_at("id", "title")
  end

  test "get_board_task needs exactly one of task_id and task_number" do
    both = call_tool("get_board_task", { project_id: @project.id, task_id: @task.id, task_number: @task.number })
    neither = call_tool("get_board_task", { project_id: @project.id })

    assert tool_error?(both)
    assert tool_error?(neither)
  end

  test "list_board_tasks rows carry the board number and search by it or by title" do
    second = create(:board_task, board: @board, board_column: @done, title: "Second task")

    rows = payload(call_tool("list_board_tasks", { project_id: @project.id }))["tasks"]
    assert_equal [ [ @task.number, "First task" ], [ second.number, "Second task" ] ],
                 rows.map { |t| t.values_at("number", "title") }

    assert_equal [ "Second task" ], listed_titles(query: "##{second.number}")
    assert_equal [ "First task" ], listed_titles(query: "first")
  end

  test "every task tool takes the #N people see on the board" do
    foreign_task
    second = create(:board_task, board: @board, board_column: @todo, title: "Second task")
    assert_not_equal second.id, second.number
    by_number = { project_id: @project.id, task_number: second.number }

    moved = payload(call_tool("move_board_task", by_number.merge(column_id: @done.id)))
    assert_equal [ second.id, second.number ], moved.values_at("id", "number")
    assert_not tool_error?(call_tool("update_board_task", by_number.merge(priority: "high")))
    assert_not tool_error?(call_tool("add_board_comment", by_number.merge(body: "by number")))
    comments = payload(call_tool("list_board_comments", by_number))

    assert_equal [ @done.id, "high" ], second.reload.values_at(:board_column_id, :priority)
    assert_equal second.number, comments["task_number"]
    assert_equal [ "by number" ], comments["comments"].map { |c| c["body"] }
    assert_equal @todo.id, @task.reload.board_column_id
    assert_empty @task.task_comments
  end

  test "an id that matches no task is refused with a pointer to task_number" do
    missing_id = BoardTask.maximum(:id) + 1

    body = call_tool("move_board_task", { project_id: @project.id, task_id: missing_id, column_id: @done.id })

    assert tool_error?(body)
    assert_match(/no task has id #{missing_id}.*task_number/,
                 body.dig("result", "content").map { |c| c["text"] }.join(" "))
  end

  test "create_board_task creates a task in the target column" do
    body = call_tool("create_board_task",
                     { project_id: @project.id, column_id: @todo.id, title: "New", description: "d" })
    created = payload(body)
    assert_not tool_error?(body)
    assert BoardTask.exists?(created["id"])
    assert_equal "To Do", created["column"]
  end

  test "create_board_task needs a column, in a one-board project too" do
    body = call_tool("create_board_task", { project_id: @project.id, title: "Anywhere" })

    assert tool_error?(body)
    assert_match(/column_id/, error_text(body))
    assert_not BoardTask.exists?(title: "Anywhere")
  end

  test "create_board_task with a board puts the task in that board's column" do
    second_board

    created = payload(call_tool("create_board_task", { project_id: @project.id, board: "ops", column_id: @done.id,
                                                       title: "On ops" }))

    assert_equal [ "Done", [ @board.key, "OPS" ] ], created.values_at("column", "boards")
  end

  test "create_board_task refuses a column that is not on the board given" do
    second_board

    body = call_tool("create_board_task", { project_id: @project.id, board: "OPS", column_id: @todo.id, title: "X" })

    assert tool_error?(body)
    assert_equal %(column "To Do" is not on board OPS; it is on #{@board.label}.), error_text(body)
  end

  test "create_board_task can assign the task on creation" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)

    created = payload(call_tool("create_board_task",
                                { project_id: @project.id, column_id: @todo.id,
                                  title: "Assigned on create", assignee_id: member.id }))
    assert_equal member.id, created["assignee_id"]
    assert_equal member.id, BoardTask.find(created["id"]).assignee_id
  end

  test "create_board_task refuses an assignee who cannot reach the project" do
    outsider = create(:user, :with_company)

    body = call_tool("create_board_task",
                     { project_id: @project.id, column_id: @todo.id, title: "Nope", assignee_id: outsider.id })
    assert tool_error?(body)
    assert_match(/member of the project/i, body.dig("result", "content").map { |c| c["text"] }.join(" "))
    assert_not BoardTask.exists?(title: "Nope")
  end

  test "update_board_task updates fields" do
    body = call_tool("update_board_task", { project_id: @project.id, task_id: @task.id, priority: "high" })
    assert_not tool_error?(body)
    assert_equal "high", @task.reload.priority
  end

  test "update_board_task assigns and then unassigns a project member" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)

    assigned = call_tool("update_board_task",
                         { project_id: @project.id, task_id: @task.id, assignee_id: member.id })
    assert_not tool_error?(assigned)
    assert_equal member.id, @task.reload.assignee_id
    assert_equal member.id, payload(assigned)["assignee_id"]
    detail = payload(call_tool("get_board_task", { project_id: @project.id, task_id: @task.id }))
    assert_equal member.id, detail["assignee_id"]

    cleared = call_tool("update_board_task",
                        { project_id: @project.id, task_id: @task.id, unassign: true })
    assert_not tool_error?(cleared)
    assert_nil @task.reload.assignee_id
  end

  test "update_board_task refuses an assignee who cannot reach the project" do
    outsider = create(:user, :with_company)

    body = call_tool("update_board_task",
                     { project_id: @project.id, task_id: @task.id, assignee_id: outsider.id })
    assert tool_error?(body)
    assert_match(/member of the project/i, body.dig("result", "content").map { |c| c["text"] }.join(" "))
    assert_nil @task.reload.assignee_id
  end

  test "update_board_task rejects assignee_id together with unassign" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)
    @task.update!(assignee: member)

    body = call_tool("update_board_task",
                     { project_id: @project.id, task_id: @task.id, assignee_id: member.id, unassign: true })
    assert tool_error?(body)
    assert_match(/one of assignee_id, assignee_team_id or unassign/i, body.dig("result", "content").map { |c| c["text"] }.join(" "))
    assert_equal member.id, @task.reload.assignee_id
  end

  test "archive_board_task round-trips and the state shows in get_board_task" do
    archived = call_tool("archive_board_task", { project_id: @project.id, task_id: @task.id })
    assert_not tool_error?(archived)
    assert payload(archived)["archived"]
    assert @task.reload.archived_at.present?

    detail = payload(call_tool("get_board_task", { project_id: @project.id, task_id: @task.id }))
    assert detail["archived"]

    restored = call_tool("archive_board_task", { project_id: @project.id, task_id: @task.id, archived: false })
    assert_not tool_error?(restored)
    assert_equal false, payload(restored)["archived"] # rubocop:disable Minitest/RefuteFalse
    assert_nil @task.reload.archived_at

    back = payload(call_tool("get_board_task", { project_id: @project.id, task_id: @task.id }))
    assert_equal false, back["archived"] # rubocop:disable Minitest/RefuteFalse
  end

  # The round-trip above goes through archive_board_task; this pins get_board_task
  # to the persisted archived_at on its own, for both states.
  test "get_board_task exposes the persisted archive state" do
    archived = create(:board_task, board: @board, board_column: @todo,
                      title: "Archived task", archived_at: Time.current)

    active_detail = payload(call_tool("get_board_task", { project_id: @project.id, task_id: @task.id }))
    assert_includes active_detail.keys, "archived"
    assert_equal false, active_detail["archived"] # rubocop:disable Minitest/RefuteFalse

    archived_detail = payload(call_tool("get_board_task", { project_id: @project.id, task_id: archived.id }))
    assert archived_detail["archived"]
  end

  test "archive_board_task requires write access" do
    viewer = create(:user, :viewer, company: @company)
    @project.add_collaborator(viewer)
    vtoken = viewer.regenerate_mcp_token!

    body = call_tool("archive_board_task", { project_id: @project.id, task_id: @task.id }, token: vtoken)
    assert tool_error?(body)
    assert_match(/not allowed/i, body.dig("result", "content").first["text"])
    assert_nil @task.reload.archived_at
  end

  test "delete_board_task destroys the task and its comments" do
    create(:task_comment, board_task: @task, author: @user)

    body = call_tool("delete_board_task", { project_id: @project.id, task_id: @task.id })
    assert_not tool_error?(body)
    assert_equal @task.id, payload(body)["deleted_task_id"]
    assert_not BoardTask.exists?(@task.id)
    assert_empty TaskComment.where(board_task_id: @task.id)
  end

  test "delete_board_task is rejected while the task has an active workflow run" do
    create(:workflow_run, :running, project: @project, board_task: @task, user: @user)

    body = call_tool("delete_board_task", { project_id: @project.id, task_id: @task.id })
    assert tool_error?(body)
    assert_match(/active workflow runs/i, body.dig("result", "content").map { |c| c["text"] }.join(" "))
    assert BoardTask.exists?(@task.id)
  end

  test "delete_board_task requires write access" do
    viewer = create(:user, :viewer, company: @company)
    @project.add_collaborator(viewer)
    vtoken = viewer.regenerate_mcp_token!

    body = call_tool("delete_board_task", { project_id: @project.id, task_id: @task.id }, token: vtoken)
    assert tool_error?(body)
    assert_match(/not allowed/i, body.dig("result", "content").first["text"])
    assert BoardTask.exists?(@task.id)
  end

  test "delete_board_task cannot reach another company's task" do
    other = foreign_task

    body = call_tool("delete_board_task",
                     { project_id: other.project.id, task_id: other.id })
    assert tool_error?(body)
    assert BoardTask.exists?(other.id)
  end

  test "list_project_members returns assignable users with roles" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)

    members = payload(call_tool("list_project_members", { project_id: @project.id }))["members"]
    assert_equal [ "owner", "collaborator" ], members.map { |m| m["role"] }
    assert_equal [ @user.id, member.id ], members.map { |m| m["id"] }
  end

  test "list_project_members omits a collaborator whose company membership was revoked" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)
    member.company_memberships.find_by(company: @company).revoke!

    members = payload(call_tool("list_project_members", { project_id: @project.id }))["members"]
    assert_equal [ @user.id ], members.map { |m| m["id"] }
  end

  test "move_board_task moves to another column" do
    body = call_tool("move_board_task", { project_id: @project.id, task_id: @task.id, column_id: @done.id })
    assert_not tool_error?(body)
    assert_equal @done.id, @task.reload.board_column_id
    assert_equal [ @board.key ], payload(body)["boards"]
    assert_equal "human", BoardActivity.where(board_task: @task, event_type: "task_moved").last.actor_type
  end

  test "move_board_task with a board refuses a column that board does not hold" do
    second_board

    off = call_tool("move_board_task", { project_id: @project.id, board: "OPS", task_id: @task.id, column_id: @todo.id })
    on = call_tool("move_board_task", { project_id: @project.id, board: "OPS", task_id: @task.id, column_id: @done.id })

    assert tool_error?(off)
    assert_equal %(column "To Do" is not on board OPS; it is on #{@board.label}.), error_text(off)
    assert_not tool_error?(on)
    assert_equal @done.id, @task.reload.board_column_id
  end

  test "a column id of another project is not found" do
    foreign_column = foreign_task.board_column

    moved = call_tool("move_board_task", { project_id: @project.id, task_id: @task.id, column_id: foreign_column.id })
    created = call_tool("create_board_task", { project_id: @project.id, column_id: foreign_column.id, title: "X" })
    renamed = call_tool("update_board_column", { project_id: @project.id, column_id: foreign_column.id, name: "Mine" })
    deleted = call_tool("delete_board_column", { project_id: @project.id, column_id: foreign_column.id })

    [ moved, created, renamed, deleted ].each do |body|
      assert tool_error?(body)
      assert_equal "Column #{foreign_column.id} not found in this project", error_text(body)
    end
    assert_equal @todo.id, @task.reload.board_column_id
    assert_equal "To Do", foreign_column.reload.name
  end

  test "add_board_comment and list_board_comments round-trip" do
    body = call_tool("add_board_comment", { project_id: @project.id, task_id: @task.id, body: "hello" })
    assert_not tool_error?(body)
    comments = payload(call_tool("list_board_comments", { project_id: @project.id, task_id: @task.id }))["comments"]
    assert_equal "hello", comments.first["body"]
    assert_equal "human", comments.first["author_type"]
    url = "#{Settings.protocol}://#{Settings.domain}/company/#{@company.slug}/projects/#{@project.id}" \
          "/tasks/#{@task.number}#comment-#{payload(body)["id"]}"
    assert_equal [ url, url ], [ payload(body)["url"], comments.first["url"] ]
  end

  test "a comment asks a member with an @mention, and list_mentions reports it until they reply" do
    member = create(:user, company: @company, name: "Ana Ruiz")
    @project.add_collaborator(member)
    body = call_tool("add_board_comment", { project_id: @project.id, task_id: @task.id,
                                            body: "@[Ana Ruiz](user:#{member.id}) which provider?" })
    assert_equal [ "Ana Ruiz" ], payload(body)["mentions"]

    listed = payload(call_tool("list_board_comments", { project_id: @project.id, task_id: @task.id }))["comments"]
    assert_equal [ "Ana Ruiz" ], listed.first["mentions"].pluck("name")
    open_rows = payload(call_tool("list_mentions", { project_id: @project.id, user_id: member.id }))["mentions"]
    assert_equal [ [ "Ana Ruiz", payload(body)["url"] ] ], open_rows.map { |row| [ row["waiting_on"]["name"], row["url"] ] }

    reply = call_tool("add_board_comment", { project_id: @project.id, task_id: @task.id, body: "Google",
                                             reply_to: payload(body)["id"] }, token: member.regenerate_mcp_token!)
    assert_equal payload(body)["id"], payload(reply)["parent_id"]
    listed = payload(call_tool("list_board_comments", { project_id: @project.id, task_id: @task.id }))["comments"]
    assert_equal [ payload(body)["id"], nil ], listed.pluck("parent_id")

    assert_empty payload(call_tool("list_mentions", { project_id: @project.id }))["mentions"]
    answered = payload(call_tool("list_mentions", { project_id: @project.id, state: "answered" }))["mentions"]
    assert_equal [ "Ana Ruiz" ], answered.pluck("answered_by")
  end

  test "answer_mention marks a question answered for the asker, and refuses someone not involved" do
    member = create(:user, company: @company, name: "Ana Ruiz")
    @project.add_collaborator(member)
    comment = TaskService.add_comment(task: @task, params: { body: "@[Ana Ruiz](user:#{member.id}) which?" },
                                      actor: @user)
    mention = comment.mentions.sole
    outsider = create(:user, company: @company)
    @project.add_collaborator(outsider)

    refused = call_tool("answer_mention", { project_id: @project.id, mention_id: mention.id },
                        token: outsider.regenerate_mcp_token!)
    assert tool_error?(refused)
    assert_not mention.reload.answered?

    body = call_tool("answer_mention", { project_id: @project.id, mention_id: mention.id })
    assert_not tool_error?(body)
    assert_equal [ mention.id, @user.name ], payload(body)["mention"].values_at("id", "answered_by")
    assert_empty payload(call_tool("list_mentions", { project_id: @project.id }))["mentions"]
  end

  test "update_board_comment edits the caller's own recent comment" do
    comment = create(:task_comment, board_task: @task, author: @user, body: "draft")

    body = call_tool("update_board_comment",
                     { project_id: @project.id, task_number: @task.number, comment_id: comment.id, body: "final" })

    assert_not tool_error?(body)
    assert_equal "final", payload(body)["body"]
    assert_equal "final", comment.reload.body
    assert BoardActivity.exists?(board_task: @task, event_type: "comment_updated")
  end

  test "update_board_comment refuses what the UI refuses to edit" do
    someone_elses = create(:task_comment, board_task: @task, author: create(:user), body: "theirs")
    an_agents = create(:task_comment, board_task: @task, author: @user, author_type: :agent, body: "agent")
    too_old = create(:task_comment, board_task: @task, author: @user, body: "old", created_at: 4.hours.ago)

    [ someone_elses, an_agents, too_old ].each do |comment|
      body = call_tool("update_board_comment",
                       { project_id: @project.id, task_id: @task.id, comment_id: comment.id, body: "changed" })

      assert tool_error?(body), "expected comment #{comment.body.inspect} to be refused"
      assert_match(/Only your own comment/, body.dig("result", "content").map { |c| c["text"] }.join(" "))
      assert_not_equal "changed", comment.reload.body
    end
  end

  test "update_board_comment does not reach a comment on another task" do
    other_task = create(:board_task, board: @board, board_column: @todo, title: "Second task")
    comment = create(:task_comment, board_task: other_task, author: @user, body: "elsewhere")

    body = call_tool("update_board_comment",
                     { project_id: @project.id, task_id: @task.id, comment_id: comment.id, body: "changed" })

    assert tool_error?(body)
    assert_equal "elsewhere", comment.reload.body
  end

  test "list_boards gives every board with its version and columns, and the columns on no board" do
    second_board
    icebox = create(:board_column, project: @project, name: "Icebox")

    listed = payload(call_tool("list_boards", { project_id: @project.id }))

    assert_equal [ [ @board.key, [ "To Do", "Done" ] ], [ "OPS", %w[Triage Done] ] ],
                 listed["boards"].map { |b| [ b["key"], b["columns"].pluck("name") ] }
    assert_equal @board.reload.lock_version, listed["boards"].first["version"]
    assert_equal [ { "id" => icebox.id, "name" => "Icebox" } ], listed["not_on_any_board"]
  end

  test "create_board, update_board and delete_board shape boards over the project's columns" do
    created = payload(call_tool("create_board", { project_id: @project.id, name: "QA", column_ids: [ @done.id ],
                                                  new_columns: [ { name: "Testing" } ] }))
    assert_equal [ "QA", %w[Done Testing] ], [ created["key"], created["columns"].pluck("name") ]

    stale = created["version"]
    updated = payload(call_tool("update_board", { project_id: @project.id, board: "QA", version: stale,
                                                  name: "Quality", column_ids: [ @todo.id ] }))
    assert_equal [ "Quality", [ "To Do" ] ], [ updated["name"], updated["columns"].pluck("name") ]

    conflict = call_tool("update_board", { project_id: @project.id, board: "QA", version: stale, name: "Q" })
    assert tool_error?(conflict)
    assert_equal "Quality changed since you loaded it. Reload and try again.", error_text(conflict)

    deleted = payload(call_tool("delete_board", { project_id: @project.id, board: "QA" }))
    assert_equal({ "deleted" => "QA", "columns_on_no_board" => [] }, deleted)
    assert @project.board_columns.exists?(name: "Testing")
    assert_equal "Cannot delete the last board of this project.",
                 error_text(call_tool("delete_board", { project_id: @project.id, board: @board.key }))
  end

  test "create_board refuses what the New board dialog refuses" do
    taken = call_tool("create_board", { project_id: @project.id, name: "Ops", key: @board.key, column_ids: [ @done.id ] })
    no_columns = call_tool("create_board", { project_id: @project.id, name: "Ops" })

    assert_equal "#{@board.key} is already used by #{@board.name}.", error_text(taken)
    assert_equal "Add at least one column.", error_text(no_columns)
  end

  test "a viewer lists boards but cannot create one" do
    viewer = create(:user, :viewer, company: @company)
    @project.add_collaborator(viewer)
    token = viewer.regenerate_mcp_token!

    assert_not tool_error?(call_tool("list_boards", { project_id: @project.id }, token: token))
    assert tool_error?(call_tool("create_board", { project_id: @project.id, name: "QA", column_ids: [ @done.id ] },
                                 token: token))
  end

  test "setup_board builds the board a fresh project does not have" do
    fresh = create(:project, company: @company, owner: @user)
    assert_empty fresh.boards

    created = payload(call_tool("setup_board", { project_id: fresh.id, preset: "simple_kanban" }))
    assert_equal %w[Backlog In\ Progress Done], created["columns"].map { |c| c["name"] }
    assert_equal [ 1, 2, 3 ], created["columns"].map { |c| c["position"] }
    assert_equal [ "Default", "DEF" ], created.values_at("name", "key")
    assert_equal [ [ "Default", "DEF" ] ], fresh.reload.boards.pluck(:name, :key)

    # The rest of the board surface only works once the board exists.
    task = call_tool("create_board_task",
                     { project_id: fresh.id, column_id: created["columns"].first["id"], title: "First" })
    assert_not tool_error?(task)
  end

  test "setup_board refuses a second board and an unknown preset" do
    existing = call_tool("setup_board", { project_id: @project.id, preset: "dev_team" })
    assert tool_error?(existing)
    assert_match(/already has a board/i, existing.dig("result", "content").map { |c| c["text"] }.join(" "))
    assert_equal [ @board.id ], @project.reload.boards.ids

    # An unknown preset never reaches the handler: the declared enum is
    # enforced by the MCP SDK before dispatch.
    fresh = create(:project, company: @company, owner: @user)
    unknown = call_tool("setup_board", { project_id: fresh.id, preset: "kanban_deluxe" })
    assert_match(/not one of/i, unknown.to_json)
    assert_empty fresh.reload.boards
  end

  test "setup_board works for a collaborator and is refused to a viewer" do
    fresh = create(:project, company: @company, owner: @user)
    viewer = create(:user, :viewer, company: @company)
    fresh.add_collaborator(viewer)

    refused = call_tool("setup_board", { project_id: fresh.id, preset: "simple_kanban" },
                        token: viewer.regenerate_mcp_token!)
    assert tool_error?(refused)
    assert_match(/not allowed/i, refused.dig("result", "content").map { |c| c["text"] }.join(" "))
    assert_empty fresh.reload.boards

    member = create(:user, company: @company)
    fresh.add_collaborator(member)
    created = call_tool("setup_board", { project_id: fresh.id, preset: "simple_kanban" },
                        token: member.regenerate_mcp_token!)
    assert_not tool_error?(created)
    assert_equal 1, fresh.reload.boards.count
  end

  test "board column create / update / reorder / delete" do
    created = payload(call_tool("create_board_column", { project_id: @project.id, name: "Review", purpose: "PRs" }))
    cid = created["id"]
    assert BoardColumn.exists?(cid)

    assert_not tool_error?(call_tool("update_board_column", { project_id: @project.id, column_id: cid, name: "In Review" }))
    assert_equal "In Review", BoardColumn.find(cid).name

    reordered = call_tool("reorder_board_columns",
                          { project_id: @project.id, column_ids: [ @done.id, cid, @todo.id ] })
    assert_not tool_error?(reordered)
    assert_equal [ @done.id, cid, @todo.id ], @board.ordered_column_ids
    assert_equal @board.key, payload(reordered)["board"]

    assert_not tool_error?(call_tool("delete_board_column", { project_id: @project.id, column_id: cid }))
    assert_not BoardColumn.exists?(cid)
  end

  test "create_board_column inserts at an occupied position instead of failing" do
    inserted = call_tool("create_board_column", { project_id: @project.id, name: "Review", position: 2 })
    assert_not tool_error?(inserted)
    assert_equal 2, payload(inserted)["position"]
    assert_equal [ [ "To Do", 1 ], [ "Review", 2 ], [ "Done", 3 ] ],
                 @board.ordered_columns.map { |c| [ c.name, c.board_position ] }

    head = call_tool("create_board_column", { project_id: @project.id, name: "Backlog", position: 1 })
    assert_not tool_error?(head)
    assert_equal [ [ "Backlog", 1 ], [ "To Do", 2 ], [ "Review", 3 ], [ "Done", 4 ] ],
                 @board.ordered_columns.map { |c| [ c.name, c.board_position ] }

    appended = call_tool("create_board_column", { project_id: @project.id, name: "Archive" })
    assert_equal 5, payload(appended)["position"]
  end

  test "create_board_column needs a board in a project with two, and a name no column has" do
    second_board

    unnamed = call_tool("create_board_column", { project_id: @project.id, name: "Review" })
    taken = call_tool("create_board_column", { project_id: @project.id, board: "OPS", name: "to do" })
    created = payload(call_tool("create_board_column", { project_id: @project.id, board: "OPS", name: "Review" }))

    assert tool_error?(unnamed)
    assert_equal Boards::BoardRequired.new(@project.boards.to_a).message, error_text(unnamed)
    assert tool_error?(taken)
    assert_equal "To Do already exists on #{@board.name}. Pick another name.", error_text(taken)
    assert_equal [ "OPS", 3 ], created.values_at("board", "position")
    assert_equal [ "Triage", "Done", "Review" ], second_board.ordered_columns.map(&:name)
  end

  test "reorder_board_columns orders the board given and refuses a column it does not hold" do
    second_board

    refused = call_tool("reorder_board_columns", { project_id: @project.id, board: "OPS", column_ids: [ @todo.id ] })
    reordered = call_tool("reorder_board_columns",
                          { project_id: @project.id, board: "OPS", column_ids: [ @done.id, @ops_column.id ] })

    assert tool_error?(refused)
    assert_equal "Columns not on board OPS: #{@todo.id}", error_text(refused)
    assert_not tool_error?(reordered)
    assert_equal [ @done.id, @ops_column.id ], second_board.ordered_column_ids
    assert_equal [ @todo.id, @done.id ], @board.ordered_column_ids
  end

  test "delete_board_column is rejected while the column holds tasks, archived ones too" do
    body = call_tool("delete_board_column", { project_id: @project.id, column_id: @todo.id })
    assert tool_error?(body)
    assert_equal "To Do has 1 task. Move it to another column, then delete the column.", error_text(body)

    create(:board_task, board_column: @done, title: "Old", archived_at: Time.current)
    archived_only = call_tool("delete_board_column", { project_id: @project.id, column_id: @done.id })
    assert tool_error?(archived_only)
    assert_equal "Done has 1 archived task. Move it to another column, then delete the column.", error_text(archived_only)
    assert_equal [ @todo.id, @done.id ], @board.ordered_column_ids
  end

  test "a collaborator manages columns; a viewer cannot" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)
    created = call_tool("create_board_column", { project_id: @project.id, name: "X" },
                        token: member.regenerate_mcp_token!)
    assert_not tool_error?(created)
    assert BoardColumn.exists?(payload(created)["id"])

    viewer = create(:user, :viewer, company: @company)
    @project.add_collaborator(viewer)
    refused = call_tool("create_board_column", { project_id: @project.id, name: "Y" },
                        token: viewer.regenerate_mcp_token!)
    assert tool_error?(refused)
    assert_match(/not allowed/i, refused.dig("result", "content").map { |c| c["text"] }.join(" "))
    assert_not @board.board_columns.exists?(name: "Y")
  end

  test "list_gates exposes a task's gates and delete_gate clears one" do
    gate = @task.gates.create!(gate_type: "github_checks_completed", creator: @user,
                               metadata: { "repo_full_name" => "acme/app", "pr_number" => 7 })

    gates = payload(call_tool("list_gates", { project_id: @project.id, task_id: @task.id }))["gates"]
    assert_equal [ gate.id ], gates.map { |g| g["id"] }
    assert_equal "github_checks_completed", gates.first["gate_type"]
    assert_equal "pending", gates.first["status"]
    assert_equal 7, gates.first["metadata"]["pr_number"]
    assert_equal @user.name, gates.first["creator"]

    detail = payload(call_tool("get_board_task", { project_id: @project.id, task_id: @task.id }))
    assert_equal [ gate.id ], detail["pending_gates"].map { |g| g["id"] }

    deleted = call_tool("delete_gate", { project_id: @project.id, gate_id: gate.id })
    assert_not tool_error?(deleted)
    assert_equal gate.id, payload(deleted)["deleted_gate_id"]
    assert_not Gate.exists?(gate.id)
    assert_empty payload(call_tool("list_gates", { project_id: @project.id, task_id: @task.id }))["gates"]
  end

  test "gate tools cannot reach another company's board" do
    other_task = foreign_task
    other_gate = other_task.gates.create!(gate_type: "github_workflow_completed", creator: other_task.assignee)

    stolen = call_tool("delete_gate", { project_id: @project.id, gate_id: other_gate.id })
    assert tool_error?(stolen)
    assert_match(/not found/i, stolen.dig("result", "content").map { |c| c["text"] }.join(" "))
    assert Gate.exists?(other_gate.id)

    listed = call_tool("list_gates", { project_id: other_task.project.id, task_id: other_task.id })
    assert tool_error?(listed)

    archived = call_tool("archive_board_task",
                         { project_id: other_task.project.id, task_id: other_task.id })
    assert tool_error?(archived)
    assert_nil other_task.reload.archived_at
  end

  test "unknown / inaccessible project is not found" do
    other = create(:user, :with_company)
    other_project = create(:project, company: other.companies.first, owner: other)

    body = call_tool("list_board_columns", { project_id: other_project.id })
    assert tool_error?(body)
    assert_match(/not found/i, body.dig("result", "content").first["text"])
  end

  test "a read-only viewer can read but not create tasks" do
    viewer = create(:user, :viewer, company: @company)
    @project.add_collaborator(viewer)
    vtoken = viewer.regenerate_mcp_token!

    read = call_tool("list_board_tasks", { project_id: @project.id }, token: vtoken)
    assert_not tool_error?(read)

    write = call_tool("create_board_task",
                      { project_id: @project.id, column_id: @todo.id, title: "nope" }, token: vtoken)
    assert tool_error?(write)
    assert_match(/not allowed/i, write.dig("result", "content").first["text"])
  end
end
