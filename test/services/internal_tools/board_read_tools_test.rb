# frozen_string_literal: true

require "test_helper"

class InternalTools::BoardReadToolsTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @board = create(:board, project: @project)
    @col1 = create(:board_column, board: @board, name: "Backlog", position: 1, purpose: "New tasks")
    @col2 = create(:board_column, board: @board, name: "In Dev", position: 2, purpose: "Active dev")
    @task = create(:board_task, board: @board, board_column: @col1, title: "Test task", description: "Do something", tags: [ "frontend" ])

    workflow = create(:workflow, scope: @project)
    step = create(:step, workflow: workflow)
    @workflow_run = create(:workflow_run, workflow: workflow, project: @project, user: @user, board_task: @task)
    @step_run = create(:step_run, workflow_run: @workflow_run, step: step)

    @session = create(:terminal_session, :running, :agent_session,
      user: @user, project: @project, mode: "non_interactive", initial_prompt: "do work")
    @step_run.update!(terminal_session: @session)
    @session.reload
  end

  # === board_list_tasks ===

  def list_tasks(**params)
    result = InternalTools::BoardListTasks.new(params: params, session: @session).execute
    assert_equal 0, result[:exit_code]
    JSON.parse(result[:stdout])
  end

  test "board_list_tasks returns a page of tasks with the project's total" do
    data = list_tasks
    assert_equal 1, data["total"]
    assert_equal 0, data["offset"]
    assert_equal InternalTools::BoardListTasks::DEFAULT_LIMIT, data["limit"]
    assert_equal false, data["has_more"] # rubocop:disable Minitest/RefuteFalse
    assert_equal 1, data["tasks"].size
    assert_equal "Test task", data["tasks"].first["title"]
    assert_equal @task.id, data["tasks"].first["id"]
  end

  test "board_list_tasks omits descriptions and points at board_get_task instead" do
    row = list_tasks["tasks"].first

    assert_not row.key?("description")
    # Everything a card needs to be read without the description is still there.
    assert_equal [ "frontend" ], row["tags"]
    assert_equal 0, row["comments_count"]
    assert_equal [], row["pending_gates"]
  end

  test "board_list_tasks pages through the board in a stable column-then-position order" do
    # A second column's tasks reuse positions 1..n, which is what an unstable
    # order would interleave differently on every page.
    second = create(:board_task, board: @board, board_column: @col1, title: "Second")
    third = create(:board_task, board: @board, board_column: @col2, title: "Third")

    first_page = list_tasks(limit: 2)
    assert_equal [ @task.title, second.title ], first_page["tasks"].map { |t| t["title"] }
    assert_equal 3, first_page["total"]
    assert first_page["has_more"]

    second_page = list_tasks(limit: 2, offset: 2)
    assert_equal [ third.title ], second_page["tasks"].map { |t| t["title"] }
    assert_equal 3, second_page["total"]
    assert_equal false, second_page["has_more"] # rubocop:disable Minitest/RefuteFalse
  end

  test "board_list_tasks caps the page size and floors the offset" do
    data = list_tasks(limit: 5_000, offset: -10)

    assert_equal InternalTools::BoardListTasks::MAX_LIMIT, data["limit"]
    assert_equal 0, data["offset"]
  end

  test "board_list_tasks counts the whole filtered set, not the page" do
    create_list(:board_task, 4, board: @board, board_column: @col2, tags: [ "frontend" ])

    data = list_tasks(tag: "frontend", limit: 2)

    assert_equal 5, data["total"]
    assert_equal 2, data["tasks"].size
    assert data["has_more"]
  end

  test "board_list_tasks filters by column_name" do
    create(:board_task, board: @board, board_column: @col2, title: "Dev task")

    data = list_tasks(column_name: " in dev ")
    assert_equal 1, data["total"]
    assert_equal [ "Dev task" ], data["tasks"].map { |t| t["title"] }
  end

  test "board_list_tasks lists every task of the project in the project's column order, whichever board shows it" do
    review = create(:board, project: @project, name: "Review", key: "REV")
    approved = create(:board_task, board_column: create(:board_column, board: review, name: "Approved"))
    unplaced = create(:board_task, board_column: create(:board_column, project: @project, name: "Icebox"))
    in_dev = create(:board_task, board: @board, board_column: @col2)

    assert_equal [ @task.id, in_dev.id, approved.id, unplaced.id ], list_tasks["tasks"].pluck("id")
  end

  test "board_list_tasks with a board lists only the tasks in that board's columns" do
    review = create(:board, project: @project, name: "Review", key: "REV")
    review.place!(@col2)
    in_dev = create(:board_task, board_column: @col2)

    assert_equal [ in_dev.id ], list_tasks(board: "rev")["tasks"].pluck("id")
    assert_equal [ @task.id, in_dev.id ], list_tasks["tasks"].pluck("id")
  end

  test "board_list_tasks filters by tag" do
    create(:board_task, board: @board, board_column: @col1, title: "Other task", tags: [ "backend" ])

    data = list_tasks(tag: "frontend")
    assert_equal [ "Test task" ], data["tasks"].map { |t| t["title"] }
  end

  test "board_list_tasks leaves archived tasks out unless include_archived is set" do
    archived = create(:board_task, board: @board, board_column: @col1, title: "Old task", archived_at: Time.current)

    default = list_tasks
    assert_equal 1, default["total"]
    assert_equal [ @task.id ], default["tasks"].map { |t| t["id"] }

    everything = list_tasks(include_archived: true)
    assert_equal 2, everything["total"]
    assert_equal({ @task.id => false, archived.id => true },
                 everything["tasks"].to_h { |t| [ t["id"], t["archived"] ] })
    assert_equal "boolean",
                 InternalTools::BoardListTasks.tool_definition.input_schema.dig("properties", "include_archived", "type")
  end

  test "board_list_tasks searches by title or by the #N people see on the board" do
    login = create(:board_task, board: @board, board_column: @col2, title: "Fix login")

    by_number = list_tasks(query: "##{login.number}")
    by_title = list_tasks(query: "test")

    assert_equal [ [ login.id, login.number ] ], by_number["tasks"].map { |t| t.values_at("id", "number") }
    assert_equal [ @task.id ], by_title["tasks"].map { |t| t["id"] }
  end

  test "board_list_tasks advertises the epic filter to agents" do
    properties = InternalTools::BoardListTasks.tool_definition.input_schema["properties"]

    assert_equal "integer", properties.dig("parent_task_id", "type")
  end

  test "board_list_tasks pages only the selected epic's children and combines filters" do
    epic = create(:board_task, board: @board, board_column: @col1, task_type: :epic)
    first = create(:board_task, board: @board, board_column: @col1, parent_task: epic)
    second = create(:board_task, board: @board, board_column: @col2, parent_task: epic)
    other_epic = create(:board_task, board: @board, board_column: @col1, task_type: :epic)
    create(:board_task, board: @board, board_column: @col1, parent_task: other_epic)

    data = list_tasks(parent_task_id: epic.id, limit: 1)
    assert_equal 2, data["total"]
    assert_equal [ first.id ], data["tasks"].map { |task| task["id"] }
    assert data["has_more"]

    next_page = list_tasks(parent_task_id: epic.id, limit: 1, offset: 1)
    assert_equal [ second.id ], next_page["tasks"].map { |task| task["id"] }
    assert_equal false, next_page["has_more"] # rubocop:disable Minitest/RefuteFalse

    filtered = list_tasks(parent_task_id: epic.id, column_name: "In Dev")
    assert_equal 1, filtered["total"]
    assert_equal [ second.id ], filtered["tasks"].map { |task| task["id"] }
  end

  test "board_list_tasks cannot discover children from another board's epic" do
    other_board = create(:board, project: create(:project, company: @company, owner: @user))
    other_column = create(:board_column, board: other_board)
    epic = create(:board_task, board: other_board, board_column: other_column, task_type: :epic)
    create(:board_task, board: other_board, board_column: other_column, parent_task: epic)

    data = list_tasks(parent_task_id: epic.id)

    assert_equal 0, data["total"]
    assert_empty data["tasks"]
  end

  test "a child session can follow its context to the epic's current decision and sibling evidence" do
    epic = create(:board_task, board: @board, board_column: @col1, task_type: :epic,
      title: "Billing contract", description: "Keep the existing public endpoint")
    @task.update!(parent_task: epic)
    sibling = create(:board_task, board: @board, board_column: @col2, parent_task: epic,
      title: "Implement billing migration")
    create(:task_comment, board_task: epic, author: @user, body: "Initial proposal: rename the endpoint",
      created_at: 2.hours.ago)
    decision = "Approved: preserve /billing. " + ("Keep backwards compatibility. " * 30)
    create(:task_comment, board_task: epic, author: @user, body: decision, created_at: 1.hour.ago)
    create(:task_comment, board_task: sibling, author: @user, body: "Migration implemented in PR #123")

    context = ContextBuilders::BoardContext.new(@session).build.first.content
    assert_includes context, "##{epic.number} Billing contract (id: #{epic.id})"

    task = InternalTools::BoardGetTask.new(params: {}, session: @session).execute
    parent_id = JSON.parse(task[:stdout]).fetch("parent_task_id")
    parent = InternalTools::BoardGetTask.new(params: { task_id: parent_id }, session: @session).execute
    assert_equal "Keep the existing public endpoint", JSON.parse(parent[:stdout]).fetch("description")

    comments = InternalTools::BoardGetComments.new(params: { task_id: parent_id }, session: @session).execute
    assert_equal decision, JSON.parse(comments[:stdout]).first.fetch("body")
    assert_includes list_tasks(parent_task_id: parent_id)["tasks"].map { |row| row["id"] }, sibling.id

    evidence = InternalTools::BoardGetComments.new(params: { task_id: sibling.id }, session: @session).execute
    assert_equal "Migration implemented in PR #123", JSON.parse(evidence[:stdout]).first.fetch("body")
  end

  # 9 -> 10 with task budgets: the page's budget rows are read once for the whole page.
  #
  # The budget is what makes this a guard rather than a snapshot: it must stay
  # flat as tasks are added, and each raise needs a reason.
  #
  # 8 -> 9 with the session queue: a run whose step is waiting for a slot has to
  # read as `queued` on the card, and the runs that are waiting are resolved in
  # ONE query for the whole page. Asking per task is the shape this test exists
  # to forbid.
  test "board_list_tasks does not produce N+1 queries" do
    create_list(:board_task, 10, board: @board, board_column: @col1)

    query_count = 0
    counter = lambda do |_name, _start, _finish, _id, payload|
      next if payload[:name] == "SCHEMA" || payload[:cached]
      next if %w[BEGIN COMMIT ROLLBACK].include?(payload[:sql])
      query_count += 1
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      InternalTools::BoardListTasks.new(params: {}, session: @session).execute
    end

    assert_operator query_count, :<=, 10
  end

  # === board_get_task ===

  test "board_get_task returns full task details" do
    result = InternalTools::BoardGetTask.new(params: { task_id: @task.id }, session: @session).execute
    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert_equal @task.id, data["id"]
    assert_equal "Test task", data["title"]
    assert_equal "Do something", data["description"]
    assert_equal @col1.id, data["board_column_id"]
    assert data.key?("children_count")
    assert data.key?("comments_count")
    assert data.key?("assets_count")
  end

  test "board_get_task uses workflow_run board_task_id when no task_id param" do
    result = InternalTools::BoardGetTask.new(params: {}, session: @session).execute
    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert_equal @task.id, data["id"]
  end

  test "board_get_task finds a task by the number shown on the board, not by an id equal to it" do
    other_board = create(:board, project: create(:project, company: @company, owner: @user))
    other_column = create(:board_column, board: other_board)
    create_list(:board_task, 2, board: other_board, board_column: other_column)
    second = create(:board_task, board: @board, board_column: @col1, title: "Second")

    result = InternalTools::BoardGetTask.new(params: { task_number: 2 }, session: @session).execute

    assert_equal 0, result[:exit_code]
    assert_equal [ second.id, 2 ], JSON.parse(result[:stdout]).values_at("id", "number")
  end

  test "board_get_task refuses task_id and task_number together" do
    result = InternalTools::BoardGetTask.new(params: { task_id: @task.id, task_number: 1 }, session: @session).execute

    assert_equal 1, result[:exit_code]
    assert_includes result[:stderr], "not both"
  end

  test "board_get_task returns error for unknown task" do
    result = InternalTools::BoardGetTask.new(params: { task_id: 99999 }, session: @session).execute
    assert_equal 1, result[:exit_code]
    assert_includes result[:stderr], "Task not found"
  end

  # === board_get_comments ===

  test "board_get_comments returns comments for task" do
    create(:task_comment, board_task: @task, author: @user, body: "Looks good", tags: [ "review" ])
    create(:task_comment, board_task: @task, author: @user, body: "Agent note", author_type: :agent)

    result = InternalTools::BoardGetComments.new(params: { task_id: @task.id }, session: @session).execute
    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert_equal 2, data.size
    assert data.first.key?("author_name")
    assert data.first.key?("author_type")
    task_url = "#{Settings.protocol}://#{Settings.domain}/company/#{@company.slug}/projects/#{@project.id}/tasks/#{@task.number}"
    assert_equal @task.task_comments.order(created_at: :desc).map { |c| "#{task_url}#comment-#{c.id}" },
                 data.pluck("url")
  end

  test "board_get_comments filters by tag" do
    create(:task_comment, board_task: @task, author: @user, body: "Tagged", tags: [ "tech_design" ])
    create(:task_comment, board_task: @task, author: @user, body: "Not tagged")

    result = InternalTools::BoardGetComments.new(params: { task_id: @task.id, tag: "tech_design" }, session: @session).execute
    data = JSON.parse(result[:stdout])
    assert_equal 1, data.size
    assert_equal "Tagged", data.first["body"]
  end

  test "board_get_comments filters by author_type" do
    create(:task_comment, board_task: @task, author: @user, body: "Human comment", author_type: :human)
    create(:task_comment, board_task: @task, author: @user, body: "Agent comment", author_type: :agent)

    result = InternalTools::BoardGetComments.new(params: { task_id: @task.id, author_type: "agent" }, session: @session).execute
    data = JSON.parse(result[:stdout])
    assert_equal 1, data.size
    assert_equal "Agent comment", data.first["body"]
  end

  test "board_get_comments advertises every persisted author type and the legacy user alias" do
    types = InternalTools::BoardGetComments.tool_definition.input_schema.dig("properties", "author_type", "enum")

    assert_equal TaskComment.author_type.values + [ "user" ], types
  end

  test "board_get_comments human and legacy user filters both return human decisions" do
    create(:task_comment, board_task: @task, author: @user, body: "Approved decision", author_type: :human)
    create(:task_comment, board_task: @task, author: @user, body: "Agent proposal", author_type: :agent)

    %w[human user].each do |author_type|
      result = InternalTools::BoardGetComments.new(
        params: { task_id: @task.id, author_type: author_type }, session: @session
      ).execute

      assert_equal 0, result[:exit_code]
      assert_equal [ "Approved decision" ], JSON.parse(result[:stdout]).map { |comment| comment["body"] }
    end
  end

  test "board_get_comments limit returns only the newest comments" do
    create(:task_comment, board_task: @task, author: @user, body: "Oldest", created_at: 3.hours.ago)
    create(:task_comment, board_task: @task, author: @user, body: "Middle", created_at: 2.hours.ago)
    create(:task_comment, board_task: @task, author: @user, body: "Newest", created_at: 1.hour.ago)

    result = InternalTools::BoardGetComments.new(params: { task_id: @task.id, limit: 2 }, session: @session).execute
    data = JSON.parse(result[:stdout])
    assert_equal %w[Newest Middle], data.map { |c| c["body"] }
  end

  test "board_get_comments says who each comment asks and whether they answered" do
    comment = create(:task_comment, board_task: @task, author: @user, body: "@[Ana](user:1) ok?")
    asked = create(:user, company: @company, name: "Ana Ruiz")
    comment.mentions.create!(user: asked, resolved_at: Time.current, resolved_by: asked)

    data = JSON.parse(InternalTools::BoardGetComments.new(params: { task_id: @task.id }, session: @session).execute[:stdout])

    mention = data.sole["mentions"].sole
    assert_equal [ "user", asked.id, "Ana Ruiz", "Ana Ruiz" ], mention.values_at("kind", "user_id", "name", "resolved_by_name")
  end

  # === board_list_mentions ===

  test "board_list_mentions lists the open questions on the board, filtered by person" do
    asked = create(:user, company: @company, name: "Ana Ruiz")
    other = create(:user, company: @company, name: "Sam Lee")
    open_one = create(:task_comment, board_task: @task, author: @user, body: "@[Ana Ruiz](user:#{asked.id}) provider?")
    open_one.mentions.create!(user: asked)
    create(:task_comment, board_task: @task, author: @user, body: "budget?").mentions.create!(user: other)

    result = InternalTools::BoardListMentions.new(params: { user_id: asked.id }, session: @session).execute

    assert_equal 0, result[:exit_code]
    row = JSON.parse(result[:stdout])["mentions"].sole
    assert_equal({ "kind" => "user", "id" => asked.id, "name" => "Ana Ruiz" }, row["waiting_on"])
    assert_equal [ @task.number, "@Ana Ruiz provider?" ], row.values_at("task_number", "text")
    assert_match(/#comment-#{open_one.id}\z/, row["url"])
  end

  # === board_get_task_assets ===

  test "board_get_task_assets returns assets" do
    create(:task_asset, board_task: @task, author: @user, name: "report.md", tags: [ "qa" ])

    result = InternalTools::BoardGetTaskAssets.new(params: { task_id: @task.id }, session: @session).execute
    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert_equal 1, data.size
    assert_equal "report.md", data.first["name"]
    assert data.first.key?("file_url")
  end

  test "board_get_task_assets filters by tag" do
    create(:task_asset, board_task: @task, author: @user, name: "qa.md", tags: [ "qa" ])
    create(:task_asset, board_task: @task, author: @user, name: "other.md", tags: [ "design" ])

    result = InternalTools::BoardGetTaskAssets.new(params: { task_id: @task.id, tag: "qa" }, session: @session).execute
    data = JSON.parse(result[:stdout])
    assert_equal 1, data.size
    assert_equal "qa.md", data.first["name"]
  end

  # === board_get_board_info ===

  test "board_get_board_info returns the board with its columns" do
    result = InternalTools::BoardGetBoardInfo.new(params: {}, session: @session).execute
    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert_equal [ { "key" => @board.key, "name" => @board.name, "columns" => [ "Backlog", "In Dev" ] } ], data["boards"]
    assert_equal [ { "id" => @col1.id, "name" => "Backlog", "purpose" => "New tasks", "boards" => [ @board.key ] },
                   { "id" => @col2.id, "name" => "In Dev", "purpose" => "Active dev", "boards" => [ @board.key ] } ],
                 data["columns"]
    assert_empty data["not_on_any_board"]
    assert_empty data["fields"]
  end

  test "board_get_board_info lists every board of the project and the columns on none" do
    review = create(:board, project: @project, name: "Review", key: "REV")
    approved = create(:board_column, board: review, name: "Approved")
    review.place!(@col2, position: 1)
    icebox = create(:board_column, project: @project, name: "Icebox")

    data = JSON.parse(InternalTools::BoardGetBoardInfo.new(params: {}, session: @session).execute[:stdout])

    assert_equal [ [ @board.key, [ "Backlog", "In Dev" ] ], [ "REV", [ "In Dev", "Approved" ] ] ],
                 data["boards"].map { |board| [ board["key"], board["columns"] ] }
    assert_equal [ [ @col1.id, [ @board.key ] ], [ @col2.id, [ @board.key, "REV" ] ], [ approved.id, [ "REV" ] ],
                   [ icebox.id, [] ] ],
                 data["columns"].map { |column| [ column["id"], column["boards"] ] }
    assert_equal [ "Icebox" ], data["not_on_any_board"]
  end
end
