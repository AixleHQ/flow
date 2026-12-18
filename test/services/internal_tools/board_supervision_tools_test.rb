# frozen_string_literal: true

require "test_helper"

class InternalTools::BoardSupervisionToolsTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user    = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @board   = create(:board, project: @project)
    @todo    = create(:board_column, board: @board, name: "To Do", position: 1)
    @done    = create(:board_column, board: @board, name: "Done", position: 2)
    @task    = create(:board_task, board: @board, board_column: @todo, title: "Reviewed task")
    @other   = create(:board_task, board: @board, board_column: @todo, title: "Other task")

    @workflow = create(:workflow, scope: @project, name: "Build")
    @step     = create(:step, workflow: @workflow, name: "Compile")
    @run      = create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: @task)
    @step_run = create(:step_run, workflow_run: @run, step: @step)

    @session = create(:terminal_session, :running, :agent_session,
      user: @user, project: @project, mode: "non_interactive", initial_prompt: "review")
    @step_run.update!(terminal_session: @session)
    @session.reload
  end

  def activity(task, type, at:, actor_type: :human, **metadata)
    BoardActivity.create!(project: @project, board_task: task, event_type: type, actor_type: actor_type,
                          actor: @user, created_at: at, metadata: metadata)
  end

  def move(task, from, to, at:, **options)
    activity(task, :task_moved, at: at, from_column: from, to_column: to, **options)
  end

  def list_activity(**params)
    InternalTools::BoardListActivity.new(params: params, session: @session).execute
  end

  def analytics(**params)
    InternalTools::BoardGetTaskAnalytics.new(params: params, session: @session).execute
  end

  def runs(**params)
    InternalTools::BoardGetTaskRuns.new(params: params, session: @session).execute
  end

  def payload(result) = JSON.parse(result[:stdout])

  def other_project_task
    project = create(:project, company: @company, owner: @user)
    board = create(:board, project: project)
    column = create(:board_column, board: board, name: "Done", position: 1)
    task = create(:board_task, board: board, board_column: column, title: "Foreign task")
    BoardActivity.create!(project: project, board_task: task, event_type: :task_moved, actor_type: :human,
                          metadata: { from_column: "To Do", to_column: "Done" })
    [ task, board ]
  end

  # == board_list_activity ==

  test "board_list_activity with a board lists the activity of tasks in its columns and of no task" do
    ops = create(:board, project: @project, name: "Ops", key: "OPS")
    ops.place!(@done)
    @other.update_columns(board_column_id: @done.id)
    on_todo = activity(@task, :task_updated, at: 2.hours.ago)
    on_done = activity(@other, :task_updated, at: 1.hour.ago)
    general = BoardActivity.create!(project: @project, event_type: :board_created, actor_type: :human, actor: @user)

    ids = JSON.parse(list_activity(board: "OPS")[:stdout])["activities"].pluck("id")

    assert_includes ids, on_done.id
    assert_includes ids, general.id
    assert_not_includes ids, on_todo.id
  end

  test "lists the tasks that entered a column in a window" do
    move(@task, "To Do", "Done", at: Time.utc(2026, 11, 24, 10))
    move(@other, "To Do", "In Progress", at: Time.utc(2026, 11, 24, 11))
    move(@other, "To Do", "Done", at: Time.utc(2026, 12, 3, 9))

    body = payload(list_activity(event_types: [ "task_moved" ], to_column: " done ",
                                 from: "2026-11-23T00:00:00Z", until: "2026-11-30T00:00:00Z"))

    assert_equal @project.id, body["project_id"]
    assert_equal [ @task.number ], body["activities"].map { |row| row["task_number"] }
    row = body["activities"].sole
    assert_equal "Reviewed task", row["task_title"]
    assert_equal "human", row["actor_type"]
    assert_equal({ "from_column" => "To Do", "to_column" => "Done" }, row["details"])
  end

  test "one task's moves come back in order, oldest first on request" do
    move(@task, "To Do", "In Progress", at: 3.days.ago)
    move(@task, "In Progress", "Done", at: 1.day.ago)
    move(@other, "To Do", "Done", at: 2.days.ago)

    oldest = payload(list_activity(task_number: @task.number, order: "oldest"))["activities"]
    newest = payload(list_activity(task_number: @task.number))["activities"]

    assert_equal %w[In\ Progress Done], oldest.map { |row| row.dig("details", "to_column") }
    assert_equal oldest.reverse, newest
  end

  test "workflow events carry the workflow name and run id, and the actor type filter works" do
    activity(@task, :workflow_started, at: 2.hours.ago, actor_type: :system, workflow_name: "Build", workflow_run_id: @run.id)
    move(@task, "To Do", "Done", at: 1.hour.ago, actor_type: :agent)

    rows = payload(list_activity(actor_type: "system"))["activities"]

    assert_equal [ "workflow_started" ], rows.map { |row| row["event_type"] }
    assert_equal({ "workflow_name" => "Build", "workflow_run_id" => @run.id }, rows.sole["details"])
  end

  test "a system event with no user reads System, a human event whose user is gone reads Deleted user" do
    BoardActivity.create!(project: @project, board_task: @task, event_type: :workflow_started, actor_type: :system,
                          actor: nil, created_at: 3.hours.ago, metadata: { workflow_name: "Build" })
    BoardActivity.create!(project: @project, board_task: @task, event_type: :workflow_completed, actor_type: :system,
                          actor: @user, created_at: 2.hours.ago, metadata: { workflow_name: "Build" })
    BoardActivity.create!(project: @project, board_task: @task, event_type: :task_archived, actor_type: :human,
                          actor: nil, created_at: 1.hour.ago)

    rows = payload(list_activity(order: "oldest"))["activities"]

    assert_equal [ "System", @user.name, "Deleted user" ], rows.map { |row| row["actor"] }
  end

  test "to_column keeps only task_moved events, so event_types without task_moved return no rows" do
    move(@task, "To Do", "Done", at: 1.hour.ago)
    activity(@task, :comment_added, at: 2.hours.ago)

    assert_empty payload(list_activity(event_types: [ "comment_added" ], to_column: "Done"))["activities"]
    assert_equal 1, payload(list_activity(to_column: "Done"))["activities"].size
  end

  test "pages with limit and offset and reports has_more" do
    5.times { |i| move(@task, "To Do", "Done", at: (10 - i).hours.ago) }

    first = payload(list_activity(limit: 2))
    last = payload(list_activity(limit: 2, offset: 4))

    assert_equal 2, first["count"]
    assert first["has_more"]
    assert_equal 2, first["next_offset"]
    assert_equal 1, last["count"]
    assert_not last["has_more"]
  end

  test "an empty result is an empty list" do
    body = payload(list_activity(event_types: [ "task_moved" ]))

    assert_equal [], body["activities"]
    assert_not body["has_more"]
  end

  test "refuses unreadable filters" do
    assert_match(/Unknown event types: nope/, list_activity(event_types: [ "nope" ])[:stderr])
    assert_match(/from must be an ISO 8601/, list_activity(from: "last week")[:stderr])
    assert_match(/actor_type/, list_activity(actor_type: "robot")[:stderr])
    assert_match(/order must be/, list_activity(order: "sideways")[:stderr])
    assert_match(/Task #9999 not found/, list_activity(task_number: 9999)[:stderr])
  end

  test "a task is found by number or by id, and naming both is refused" do
    move(@task, "To Do", "Done", at: 1.hour.ago)
    move(@other, "To Do", "Done", at: 2.hours.ago)

    by_number = payload(list_activity(task_number: @task.number))["activities"]
    by_id = payload(list_activity(task_id: @task.id))["activities"]
    both = list_activity(task_number: @task.number, task_id: @task.id)

    assert_equal [ @task.number ], by_number.map { |row| row["task_number"] }.uniq
    assert_equal by_number, by_id
    assert_equal 1, both[:exit_code]
    assert_match(/Pass task_number or task_id, not both/, both[:stderr])
  end

  test "an unknown task id is refused, and so is another project's task id" do
    foreign, = other_project_task

    assert_match(/Task not found in this project/, list_activity(task_id: 0)[:stderr])
    result = list_activity(task_id: foreign.id)
    assert_equal 1, result[:exit_code]
    assert_match(/Task not found in this project/, result[:stderr])
  end

  test "another project's activity is never listed, and its task number is not found" do
    foreign, = other_project_task
    move(@task, "To Do", "Done", at: 1.hour.ago)

    body = payload(list_activity(to_column: "Done"))

    assert_equal [ @task.number ], body["activities"].map { |row| row["task_number"] }
    assert_not_includes body["activities"].map { |row| row["task_title"] }, "Foreign task"
    assert_equal 1, list_activity(task_number: foreign.number + 1000)[:exit_code]
  end

  test "lists the activity of every task of the project, whichever board shows it" do
    review = create(:board, project: @project, name: "Review", key: "REV")
    reviewed = create(:board_task, board_column: create(:board_column, board: review, name: "Approved"))
    unplaced = create(:board_task, board_column: create(:board_column, project: @project, name: "Icebox"))
    move(reviewed, "To Do", "Approved", at: 2.hours.ago)
    move(unplaced, "To Do", "Icebox", at: 1.hour.ago)

    rows = payload(list_activity)["activities"]

    assert_equal [ unplaced.number, reviewed.number ], rows.map { |row| row["task_number"] }
  end

  # == board_get_task_analytics ==

  test "analytics are what the Analytics tab resource returns for the task" do
    @task.gates.create!(gate_type: "github_checks_completed", creator: @user,
                        metadata: { "repo_full_name" => "org/app", "pr_number" => 7 })

    body = payload(analytics(task_number: @task.number))

    expected = TaskStatisticsResource.new(TaskStatisticsService.new(task: @task).call).to_h.as_json
    assert_equal expected, body["analytics"]
    assert_equal @task.number, body["task_number"]
    assert_equal 1, body["analytics"]["gateStats"].size
    assert_equal "Build", body["analytics"]["workflowBreakdowns"].sole["workflowName"]
  end

  test "analytics default to the run's task" do
    assert_equal @task.id, payload(analytics)["task_id"]
  end

  test "analytics of a task with no runs are zeros and empty lists" do
    body = payload(analytics(task_number: @other.number))["analytics"]

    assert_equal 0, body.dig("costTotals", "totalCostCents")
    assert_equal [], body["workflowBreakdowns"]
    assert_equal [], body["gateStats"]
  end

  test "analytics refuse a task of another project" do
    foreign, = other_project_task

    result = analytics(task_id: foreign.id)

    assert_equal 1, result[:exit_code]
    assert_match(/Task not found in this project/, result[:stderr])
  end

  # == board_get_task_runs ==

  test "lists a task's runs newest first with their step runs" do
    @step_run.update!(retry_count: 2, error_message: "compile failed")
    older = create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: @task,
                                  created_at: 2.days.ago)

    body = payload(runs(task_number: @task.number))

    assert_equal [ @run.id, older.id ], body["runs"].map { |row| row["id"] }
    row = body["runs"].first
    assert_equal "Build", row["workflow_name"]
    assert_equal 0, row["cost_cents"]
    assert_equal "compile failed", row["error"]
    step = row["step_runs"].sole
    assert_equal({ "name" => "Compile", "retries" => 2, "error" => "compile failed", "session_id" => @session.id },
                 step.slice("name", "retries", "error", "session_id"))
    assert_equal [], body["runs"].last["step_runs"]
  end

  test "task runs page and handle a task with none" do
    create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: @task, created_at: 1.day.ago)

    first = payload(runs(limit: 1))
    second = payload(runs(limit: 1, offset: 1))

    assert first["has_more"]
    assert_equal 1, second["count"]
    assert_not second["has_more"]
    assert_equal [], payload(runs(task_number: @other.number))["runs"]
  end

  test "task runs refuse a task of another project" do
    foreign, = other_project_task

    assert_equal 1, runs(task_id: foreign.id)[:exit_code]
  end
end
