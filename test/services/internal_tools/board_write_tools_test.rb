# frozen_string_literal: true

require "test_helper"

class InternalTools::BoardWriteToolsTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @board = create(:board, project: @project)
    @col1 = create(:board_column, board: @board, name: "Backlog", position: 1)
    @col2 = create(:board_column, board: @board, name: "In Dev", position: 2)
    @col3 = create(:board_column, board: @board, name: "QA", position: 3)
    @task = create(:board_task, board: @board, board_column: @col1, title: "Test task")

    workflow = create(:workflow, scope: @project)
    @workflow = workflow
    step = create(:step, workflow: workflow)
    @workflow_run = create(:workflow_run, workflow: workflow, project: @project, user: @user, board_task: @task)
    @step_run = create(:step_run, workflow_run: @workflow_run, step: step)

    @session = create(:terminal_session, :running, :agent_session,
      user: @user, project: @project, mode: "non_interactive", initial_prompt: "do work")
    @step_run.update!(terminal_session: @session)
    @session.reload
  end

  # A collaborator with no agent credential: they cannot own runs
  # (TaskService#can_own_runs?), and they are not the session's user.
  def assignee_on_card
    @assignee_on_card ||= create(:user, company: @company).tap { |member| @project.add_collaborator(member) }
  end

  # === board_create_task ===

  test "board_create_task creates task in specified column" do
    result = InternalTools::BoardCreateTask.new(
      params: { title: "New task", description: "Something to do", column_name: "In Dev" },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert_equal "New task", data["title"]
    assert_equal "In Dev", data["column"]
  end

  test "board_create_task finds the column by name whatever its case and spaces" do
    result = InternalTools::BoardCreateTask.new(
      params: { title: "Loose name", column_name: "  in dev " },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    assert_equal "In Dev", JSON.parse(result[:stdout])["column"]
  end

  test "board_create_task without a column names the project's boards and columns and creates nothing" do
    review = create(:board, project: @project, name: "Review", key: "REV")
    review.place!(@col3)
    create(:board_column, project: @project, name: "Icebox")

    result = assert_no_difference(-> { BoardTask.count }) do
      InternalTools::BoardCreateTask.new(params: { title: "Where?" }, session: @session).execute
    end

    assert_equal 1, result[:exit_code]
    assert_equal Boards::ColumnRequired.new(@project).message, result[:stderr]
    assert_includes result[:stderr], "- #{@board.name} (#{@board.key}): Backlog, In Dev, QA"
    assert_includes result[:stderr], "- Review (REV): QA"
    assert_includes result[:stderr], "- Not on any board: Icebox"
  end

  test "board_create_task assigns the task on creation" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)

    result = InternalTools::BoardCreateTask.new(
      params: { title: "Assigned on create", column_name: "Backlog", assignee_id: member.id },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    assert_equal member.id, JSON.parse(result[:stdout])["assignee_id"]
    assert_equal member.id, BoardTask.find(JSON.parse(result[:stdout])["id"]).assignee_id
  end

  test "board_create_task reports an assignee who cannot reach the project" do
    outsider = create(:user, :with_company)

    result = InternalTools::BoardCreateTask.new(
      params: { title: "Nope", column_name: "Backlog", assignee_id: outsider.id },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_match(/member of the project/i, result[:stderr])
    assert_not BoardTask.exists?(title: "Nope")
  end

  test "board_create_task names the project's boards when the column is unknown" do
    result = InternalTools::BoardCreateTask.new(
      params: { title: "Task", column_name: "Nonexistent" },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_equal "Column 'Nonexistent' not found in this project.\n#{Boards::Instructions.block(@project)}", result[:stderr]
    assert_includes result[:stderr], "### Boards"
  end

  test "board_create_task into a column with an auto workflow starts that workflow for the session's user" do
    @workflow.steps.each { |step| step.update!(allow_non_interactive: true) }
    ColumnWorkflowBinding.create!(board_column: @col2, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0)
    WorkflowService.stubs(:dispatch_or_leave_to_relay)
    enqueue = lambda do |workflow:, project:, user:, task:, **|
      create(:workflow_run, workflow: workflow, project: project, user: user, board_task: task)
    end

    result = WorkflowService.stub(:enqueue, enqueue) do
      InternalTools::BoardCreateTask.new(params: { title: "Auto card", column_name: "In Dev" }, session: @session).execute
    end

    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    run = WorkflowRun.find_by!(board_task_id: data["id"])
    assert_equal [ @workflow, @user ], [ run.workflow, run.user ]
    assert_nil data["column_workflow"]
  end

  test "board_create_task into a column whose workflow refuses to start says why" do
    create(:agent_credential, user: @user, company: @company)
    @workflow.steps.each { |step| step.update!(allow_non_interactive: true) }
    ColumnWorkflowBinding.create!(board_column: @col2, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0)
    create(:step, workflow: @workflow, name: "Review by hand")

    result = InternalTools::BoardCreateTask.new(params: { title: "Refused card", column_name: "In Dev" }, session: @session).execute

    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert_empty WorkflowRun.where(board_task_id: data["id"])
    reason = TriggerDispatch.joins(:trigger_event).find_by!(trigger_events: { board_task_id: data["id"] }).detail["reason"]
    assert_predicate reason, :present?
    assert_equal "not started: #{reason}", data["column_workflow"]
  end

  test "board_create_task whose column launch failed says the run has not started yet" do
    @workflow.steps.each { |step| step.update!(allow_non_interactive: true) }
    ColumnWorkflowBinding.create!(board_column: @col2, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0)
    WorkflowService.stubs(:enqueue).raises(StandardError, "database went away")

    result = InternalTools::BoardCreateTask.new(params: { title: "Retry card", column_name: "In Dev" }, session: @session).execute

    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert_equal "pending", TriggerEvent.find_by!(board_task_id: data["id"]).relay_state
    assert_equal "has not started a run yet: it will be retried in the background", data["column_workflow"]
  end

  test "board_create_task in a draft's test run creates the card without starting the column's live workflow" do
    live = create(:workflow, scope: @project, name: "Live")
    create(:step, workflow: live, allow_non_interactive: true)
    @workflow.update!(name: "Live", draft_of: live)
    ColumnWorkflowBinding.create!(board_column: @col2, workflow: live, trigger_mode: :auto, cooldown_seconds: 0)

    result = assert_no_difference(-> { TriggerEvent.count }) do
      InternalTools::BoardCreateTask.new(params: { title: "Draft card", column_name: "In Dev" }, session: @session).execute
    end

    assert_equal 0, result[:exit_code]
    assert_equal "not started: this is a test run of a workflow draft", JSON.parse(result[:stdout])["column_workflow"]
  end

  test "board_create_task with no one to run the column's workflow creates the card and says why it did not start" do
    @session.stubs(:user).returns(nil)
    @workflow.steps.each { |step| step.update!(allow_non_interactive: true) }
    ColumnWorkflowBinding.create!(board_column: @col2, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0)
    WorkflowService.stubs(:enqueue).returns(WorkflowRun.new)

    result = InternalTools::BoardCreateTask.new(params: { title: "Orphan card", column_name: "In Dev" }, session: @session).execute

    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert BoardTask.exists?(data["id"])
    assert_equal "not started: no one to run it: the session has no user and the task has no assignee who can run workflows",
                 data["column_workflow"]
  end

  test "board_create_task with an assignee who cannot run the column's workflow blames that assignee" do
    @session.stubs(:user).returns(nil)
    @workflow.steps.each { |step| step.update!(allow_non_interactive: true) }
    ColumnWorkflowBinding.create!(board_column: @col2, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0)

    result = InternalTools::BoardCreateTask.new(
      params: { title: "Assigned orphan", column_name: "In Dev", assignee_id: assignee_on_card.id }, session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    assert_equal "not started: no one to run it: the session has no user and the task's assignee cannot run workflows",
                 JSON.parse(result[:stdout])["column_workflow"]
  end

  test "board_create_task tells the person it assigns the card to, naming the agent" do
    perform_enqueued_jobs(only: Notifications::FanOutJob) do
      InternalTools::BoardCreateTask.new(params: { title: "For you", column_name: "Backlog", assignee_id: assignee_on_card.id },
                                         session: @session).execute
    end

    assigned = Notification.find_by!(user: assignee_on_card, kind: "task.assigned")
    assert_match(/\AClaude Code assigned you /, assigned.kind_definition.title(assigned).pluck(:text).join)
  end

  test "board_create_task records the task_created activity as an agent's and the session's user as its creator" do
    result = InternalTools::BoardCreateTask.new(params: { title: "Agent card", column_name: "Backlog" }, session: @session).execute

    assert_equal 0, result[:exit_code]
    task = BoardTask.find(JSON.parse(result[:stdout])["id"])
    activity = BoardActivity.find_by!(board_task: task, event_type: "task_created")
    assert_equal [ @user.id, "agent" ], [ activity.actor_id, activity.actor_type ]
    assert_equal @user, task.created_by
  end

  # === board_update_task ===

  test "board_update_task updates specified fields" do
    result = InternalTools::BoardUpdateTask.new(
      params: { task_id: @task.id, title: "Updated title", priority: "high" },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    @task.reload
    assert_equal "Updated title", @task.title
    assert_equal "high", @task.priority
  end

  test "board_update_task records the task_updated activity as an agent's" do
    result = InternalTools::BoardUpdateTask.new(params: { task_id: @task.id, title: "Renamed" }, session: @session).execute

    assert_equal 0, result[:exit_code]
    activity = BoardActivity.find_by!(board_task: @task, event_type: "task_updated")
    assert_equal [ @user.id, "agent" ], [ activity.actor_id, activity.actor_type ]
    assert_equal [ "Test task", "Renamed" ], activity.metadata.dig("changes", "title")
  end

  test "an agent reads the project's fields, writes their values and finds tasks by them" do
    @project.board_fields.create!(label: "Start date", field_type: "date")
    @project.board_fields.create!(label: "Stage", field_type: "enum", options: %w[pilot live])
    info = JSON.parse(InternalTools::BoardGetBoardInfo.new(params: {}, session: @session).execute[:stdout])
    assert_equal %w[start_date stage], info["fields"].pluck("key")

    created = InternalTools::BoardCreateTask.new(params: { title: "Pilot", column_name: "Backlog", fields: { "stage" => "pilot" } },
                                                 session: @session).execute
    assert_equal({ "stage" => "pilot" }, JSON.parse(created[:stdout])["fields"])

    updated = InternalTools::BoardUpdateTask.new(params: { task_number: @task.number,
                                                           fields: { "start_date" => "2026-12-20" } },
                                                 session: @session).execute
    assert_equal [ "fields" ], JSON.parse(updated[:stdout])["updated_fields"]
    assert_equal({ "start_date" => "2026-12-20" }, @task.reload.field_values)

    refused = InternalTools::BoardUpdateTask.new(params: { task_number: @task.number, fields: { "stage" => "done" } },
                                                 session: @session).execute
    assert_equal 1, refused[:exit_code]
    assert_match(/must be one of: pilot, live/, refused[:stderr])

    listed = InternalTools::BoardListTasks.new(params: { fields: { "start_date" => { "lte" => "2026-12-31" } } },
                                               session: @session).execute
    assert_equal [ [ @task.number, { "start_date" => "2026-12-20" } ] ],
                 JSON.parse(listed[:stdout])["tasks"].map { |t| [ t["number"], t["fields"] ] }

    unknown = InternalTools::BoardListTasks.new(params: { fields: { "start_date; --" => "x" } }, session: @session).execute
    assert_equal 1, unknown[:exit_code]
  end

  test "board_update_task returns error when no valid fields" do
    result = InternalTools::BoardUpdateTask.new(
      params: { task_id: @task.id },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_includes result[:stderr], "No valid fields"
  end

  test "board_update_task assigns and then unassigns a project member" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)

    assigned = InternalTools::BoardUpdateTask.new(
      params: { task_id: @task.id, assignee_id: member.id },
      session: @session
    ).execute

    assert_equal 0, assigned[:exit_code]
    assert_equal member.id, JSON.parse(assigned[:stdout])["assignee_id"]
    assert_equal member.id, @task.reload.assignee_id

    cleared = InternalTools::BoardUpdateTask.new(
      params: { task_id: @task.id, unassign: true },
      session: @session
    ).execute

    assert_equal 0, cleared[:exit_code]
    assert_nil @task.reload.assignee_id
  end

  test "board_update_task reports an assignee who cannot reach the project" do
    outsider = create(:user, :with_company)

    result = InternalTools::BoardUpdateTask.new(
      params: { task_id: @task.id, assignee_id: outsider.id },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_match(/member of the project/i, result[:stderr])
    assert_nil @task.reload.assignee_id
  end

  test "board_update_task rejects assignee_id together with unassign" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)
    @task.update!(assignee: member)

    result = InternalTools::BoardUpdateTask.new(
      params: { task_id: @task.id, assignee_id: member.id, unassign: true },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_match(/one of assignee_id, assignee_team_id or unassign/i, result[:stderr])
    assert_equal member.id, @task.reload.assignee_id
  end

  test "board_update_task hands a task to a team, and board_list_members names the project's teams" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)
    team = create(:project_team, project: @project, name: "Planner")
    create(:project_team_member, project_team: team, user: member)
    @task.update!(assignee: member)

    result = InternalTools::BoardUpdateTask.new(params: { task_id: @task.id, assignee_team_id: team.id }, session: @session).execute

    assert_equal 0, result[:exit_code], result[:stderr]
    assert_equal [ nil, team.id ], @task.reload.values_at(:assignee_id, :assignee_team_id)
    listed = JSON.parse(InternalTools::BoardListMembers.new(params: {}, session: @session).execute[:stdout])["teams"]
    assert_equal [ { "id" => team.id, "name" => "Planner", "strategy" => "priority", "member_ids" => [ member.id ] } ], listed

    created = InternalTools::BoardCreateTask.new(params: { title: "Plan", column_name: "Backlog", assignee_team_id: team.id },
                                                 session: @session).execute
    assert_equal team.id, JSON.parse(created[:stdout])["assignee_team_id"]
  end

  # === board_list_members ===

  test "board_list_members lists assignable users and omits revoked memberships" do
    member = create(:user, company: @company)
    @project.add_collaborator(member)
    revoked = create(:user, company: @company)
    @project.add_collaborator(revoked)
    revoked.company_memberships.find_by(company: @company).revoke!

    result = InternalTools::BoardListMembers.new(params: {}, session: @session).execute

    assert_equal 0, result[:exit_code]
    members = JSON.parse(result[:stdout])["members"]
    assert_equal [ @user.id, member.id ], members.map { |m| m["id"] }
    assert_equal [ "owner", "collaborator" ], members.map { |m| m["role"] }
  end

  test "board_update_task returns error for unknown task" do
    result = InternalTools::BoardUpdateTask.new(
      params: { task_id: 99999, title: "X" },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_includes result[:stderr], "Task not found"
  end

  # === board_move_task ===

  test "board_move_task moves task to target column" do
    TemporalService.stubs(:start_workflow)
    TemporalService.stubs(:send_signal)
    TemporalService.stubs(:cancel_workflow)

    result = InternalTools::BoardMoveTask.new(
      params: { task_id: @task.id, column_name: "In Dev" },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    @task.reload
    assert_equal @col2.id, @task.board_column_id
  end

  test "board_move_task puts the task at the position it names, and at the bottom without one" do
    TemporalService.stubs(:start_workflow)
    TemporalService.stubs(:send_signal)
    TemporalService.stubs(:cancel_workflow)
    first = create(:board_task, board: @board, board_column: @col2, position: 1, title: "First")
    second = create(:board_task, board: @board, board_column: @col2, position: 2, title: "Second")
    last = create(:board_task, board: @board, board_column: @col1, position: 2, title: "Last")

    to_top = InternalTools::BoardMoveTask.new(
      params: { task_id: @task.id, column_name: "In Dev", position: 0 }, session: @session
    ).execute
    to_bottom = InternalTools::BoardMoveTask.new(
      params: { task_id: last.id, column_name: "In Dev" }, session: @session
    ).execute

    assert_equal [ 0, 0 ], [ to_top[:exit_code], to_bottom[:exit_code] ]
    assert_equal 0, JSON.parse(to_top[:stdout])["position"]
    assert_equal [ @task.id, first.id, second.id, last.id ], @col2.board_tasks.order(:position).pluck(:id)
  end

  test "board_move_task refuses a negative position and leaves the task where it was" do
    result = InternalTools::BoardMoveTask.new(
      params: { task_id: @task.id, column_name: "In Dev", position: -1 }, session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_includes result[:stderr], "position must be a non-negative integer"
    assert_equal @col1.id, @task.reload.board_column_id
  end

  test "board tools act on the task a #N names, not on a task whose id equals it" do
    TemporalService.stubs(:start_workflow)
    TemporalService.stubs(:send_signal)
    TemporalService.stubs(:cancel_workflow)
    other_board = create(:board, project: create(:project, company: @company, owner: @user))
    create_list(:board_task, 2, board: other_board, board_column: create(:board_column, board: other_board))
    second = create(:board_task, board: @board, board_column: @col1, title: "Second")

    moved = InternalTools::BoardMoveTask.new(params: { task_number: 2, column_name: "QA" }, session: @session).execute
    commented = InternalTools::BoardAddComment.new(params: { task_number: 2, body: "by number" }, session: @session).execute

    assert_equal [ 0, 0 ], [ moved[:exit_code], commented[:exit_code] ]
    assert_equal [ second.id, 2 ], JSON.parse(moved[:stdout]).values_at("id", "number")
    assert_equal @col3.id, second.reload.board_column_id
    assert_equal [ "by number" ], second.task_comments.pluck(:body)
    assert_equal @col1.id, @task.reload.board_column_id
  end

  test "board tools point an unknown task id at task_number" do
    result = InternalTools::BoardAddComment.new(params: { task_id: 99_999, body: "x" }, session: @session).execute

    assert_equal 1, result[:exit_code]
    assert_match(/no task has id 99999.*task_number/, result[:stderr])
    assert_empty TaskComment.where(body: "x")
  end

  test "board_move_task in a draft's test run moves the card without starting the column's live workflow" do
    live = create(:workflow, scope: @project, name: "Live")
    create(:step, workflow: live, allow_non_interactive: true)
    @workflow.update!(name: "Live", draft_of: live)
    ColumnWorkflowBinding.create!(board_column: @col2, workflow: live, trigger_mode: :auto, cooldown_seconds: 0)

    result = assert_no_difference(-> { TriggerEvent.count }) do
      InternalTools::BoardMoveTask.new(params: { task_id: @task.id, column_name: "In Dev" }, session: @session).execute
    end

    assert_equal 0, result[:exit_code]
    assert_equal @col2.id, @task.reload.board_column_id
    assert_equal "not started: this is a test run of a workflow draft", JSON.parse(result[:stdout])["column_workflow"]
  end

  test "board_move_task returns error for unknown column" do
    result = InternalTools::BoardMoveTask.new(
      params: { task_id: @task.id, column_name: "Nonexistent" },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_includes result[:stderr], "not found"
  end

  # === board_add_comment ===

  test "board_move_task records the run that moved the task, for its Journey" do
    InternalTools::BoardMoveTask.new(params: { task_id: @task.id, column_name: "QA" }, session: @session).execute

    transition = @task.column_transitions.sole
    assert_equal [ @col3, @workflow_run ], [ transition.to_column, transition.workflow_run ]
  end

  test "board_move_task and board_create_task with a board refuse a column that board does not hold" do
    qa = create(:board, project: @project, name: "QA board", key: "QAB")
    qa.place!(@col3)

    error = assert_raises(Boards::ColumnOffBoard) do
      InternalTools::BoardMoveTask.new(params: { task_id: @task.id, column_name: "In Dev", board: "qab" },
                                       session: @session).execute
    end
    assert_equal %(column "In Dev" is not on board QAB; it is on #{@board.label}.), error.message
    assert_raises(Boards::ColumnOffBoard) do
      InternalTools::BoardCreateTask.new(params: { title: "X", column_name: "Backlog", board: "QAB" },
                                         session: @session).execute
    end

    moved = InternalTools::BoardMoveTask.new(params: { task_id: @task.id, column_name: "QA", board: "QAB" },
                                             session: @session).execute
    assert_equal 0, moved[:exit_code]
    assert_equal @col3, @task.reload.board_column
  end

  test "an unknown board key names the project's boards" do
    error = assert_raises(Boards::UnknownBoard) do
      InternalTools::BoardMoveTask.new(params: { task_id: @task.id, column_name: "QA", board: "OPS" },
                                       session: @session).execute
    end

    assert_equal "no board OPS: this project has #{@board.label}.", error.message
  end

  test "board_add_comment creates comment on task" do
    result = InternalTools::BoardAddComment.new(
      params: { task_id: @task.id, body: "Implementation complete", tags: [ "change_log" ] },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert data["id"].present?

    comment = TaskComment.find(data["id"])
    assert_equal "Implementation complete", comment.body
    assert_equal "agent", comment.author_type
    assert_includes comment.tags, "change_log"
    assert_equal "#{Settings.protocol}://#{Settings.domain}/company/#{@company.slug}/projects/#{@project.id}" \
                 "/tasks/#{@task.number}#comment-#{comment.id}", data["url"]
  end

  test "board_add_comment records the comment_added activity as an agent's" do
    result = InternalTools::BoardAddComment.new(params: { task_id: @task.id, body: "Progress" }, session: @session).execute

    assert_equal 0, result[:exit_code]
    activity = BoardActivity.find_by!(board_task: @task, event_type: "comment_added")
    assert_equal [ @user.id, "agent" ], [ activity.actor_id, activity.actor_type ]
  end

  test "board_add_comment asks a member with an @mention, and the question reaches their Inbox" do
    member = assignee_on_card

    perform_enqueued_jobs(only: Notifications::FanOutJob) do
      result = InternalTools::BoardAddComment.new(
        params: { task_id: @task.id, body: "@[#{member.name}](user:#{member.id}) is the copy final?" }, session: @session
      ).execute
      assert_equal [ member.name ], JSON.parse(result[:stdout])["mentions"]
    end

    item = Notification.find_by!(user: member, kind: "task.mentioned")
    assert_equal "Claude Code (agent) asked you on #1 Test task",
                 item.kind_definition.title(item).pluck(:text).join.sub(/#\d+/, "#1")
  end

  test "board_add_comment replies in a comment's thread, and refuses a comment from another task" do
    start = create(:task_comment, board_task: @task, author: @user)

    result = InternalTools::BoardAddComment.new(
      params: { task_id: @task.id, body: "Done", reply_to: start.id }, session: @session
    ).execute

    assert_equal start.id, JSON.parse(result[:stdout])["parent_id"]
    assert_equal [ "Done" ], start.replies.pluck(:body)

    other = create(:board_task, board: @board, board_column: @col1)
    elsewhere = create(:task_comment, board_task: other, author: @user)
    refused = InternalTools::BoardAddComment.new(
      params: { task_id: @task.id, body: "Done", reply_to: elsewhere.id }, session: @session
    ).execute
    assert_equal "Failed to add comment: Parent must be a comment on the same task", refused[:stderr]
  end

  test "board_answer_mention closes a question answered elsewhere and names the agent in the Inbox" do
    member = assignee_on_card
    perform_enqueued_jobs(only: Notifications::FanOutJob) do
      TaskService.add_comment(task: @task, params: { body: "@[#{member.name}](user:#{member.id}) final?" }, actor: @user)
    end
    mention = TaskCommentMention.sole

    result = InternalTools::BoardAnswerMention.new(params: { mention_id: mention.id }, session: @session).execute

    assert_equal "Claude Code (agent)", JSON.parse(result[:stdout]).dig("mention", "answered_by")
    assert_equal [ @user, "Claude Code" ], [ mention.reload.resolved_by, mention.resolved_by_agent ]
    item = Notification.find_by!(user: member, kind: "task.mentioned")
    assert_match(/answered by Claude Code \(agent\)\z/, item.kind_definition.title(item).pluck(:text).join)

    again = InternalTools::BoardAnswerMention.new(params: { mention_id: mention.id }, session: @session).execute
    assert_equal "Mention #{mention.id} was already answered by Claude Code (agent)", again[:stderr]
  end

  test "board_answer_mention does not reach a question in another project" do
    other = create(:project, company: @company, owner: @user)
    other_board = create(:board, project: other)
    other_task = create(:board_task, board: other_board, board_column: create(:board_column, board: other_board))
    mention = create(:task_comment, board_task: other_task, author: @user).mentions.create!(user: @user)

    result = InternalTools::BoardAnswerMention.new(params: { mention_id: mention.id }, session: @session).execute

    assert_equal "Mention #{mention.id} not found in this project", result[:stderr]
    assert_not mention.reload.answered?
  end

  test "board_add_comment records the session's user, not the card's assignee" do
    @task.update!(assignee: assignee_on_card)

    result = InternalTools::BoardAddComment.new(
      params: { task_id: @task.id, body: "Note" },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    assert_equal @user.id, TaskComment.last.author_id
  end

  test "an agent's comment and assignment reach the people on the task, the session's user included" do
    @task.update!(assignee: assignee_on_card)

    perform_enqueued_jobs(only: Notifications::FanOutJob) do
      InternalTools::BoardAddComment.new(params: { task_id: @task.id, body: "Ready for review" }, session: @session).execute
      InternalTools::BoardUpdateTask.new(params: { task_id: @task.id, assignee_id: @user.id }, session: @session).execute
    end

    comment = Notification.find_by!(user: assignee_on_card, kind: "task.commented")
    assert_equal "Claude Code (agent) commented on #1 Test task",
                 comment.kind_definition.title(comment).pluck(:text).join.sub(/#\d+/, "#1")
    assert_equal "/company/#{@company.slug}/projects/#{@project.id}/tasks/#{@task.number}" \
                 "#comment-#{@task.task_comments.sole.id}", comment.kind_definition.target_path(comment)
    assigned = Notification.find_by!(user: @user, kind: "task.assigned")
    assert_match(/\AClaude Code assigned you /, assigned.kind_definition.title(assigned).pluck(:text).join)
  end

  test "board_add_comment answers with an error when the session has no user" do
    @session.stubs(:user).returns(nil)

    result = InternalTools::BoardAddComment.new(params: { task_id: @task.id, body: "Note" }, session: @session).execute

    assert_equal 1, result[:exit_code]
    assert_equal 0, @task.task_comments.count
  end

  test "board_move_task records the move under the session's user, not the card's assignee" do
    @task.update!(assignee: assignee_on_card)

    result = InternalTools::BoardMoveTask.new(params: { task_id: @task.id, column_name: "In Dev" }, session: @session).execute

    assert_equal 0, result[:exit_code]
    activity = BoardActivity.where(board_task: @task, event_type: "task_moved").last
    assert_equal @user.id, activity.actor_id
  end

  test "board_move_task records the task_moved activity as an agent's" do
    result = InternalTools::BoardMoveTask.new(params: { task_id: @task.id, column_name: "In Dev" }, session: @session).execute

    assert_equal 0, result[:exit_code]
    assert_equal "agent", BoardActivity.where(board_task: @task, event_type: "task_moved").last.actor_type
  end

  test "board_move_task fires the next run for the session's user when the assignee cannot own runs" do
    @task.update!(assignee: assignee_on_card)
    @workflow.steps.each { |step| step.update!(allow_non_interactive: true) }
    ColumnWorkflowBinding.create!(board_column: @col2, workflow: @workflow, trigger_mode: :auto, cooldown_seconds: 0)
    WorkflowService.expects(:enqueue).once.with(has_entries(user: @user))
                   .returns(create(:workflow_run, workflow: @workflow, project: @project, user: @user))

    result = InternalTools::BoardMoveTask.new(params: { task_id: @task.id, column_name: "In Dev" }, session: @session).execute

    assert_equal 0, result[:exit_code]
  end

  test "board_move_task answers with an error when the session has no user" do
    @session.stubs(:user).returns(nil)

    result = InternalTools::BoardMoveTask.new(params: { task_id: @task.id, column_name: "In Dev" }, session: @session).execute

    assert_equal 1, result[:exit_code]
    assert_equal @col1.id, @task.reload.board_column_id
  end

  # === board_archive_task ===

  test "board_archive_task archives a task as the session's agent and unarchives it with archived false" do
    @task.update!(assignee: assignee_on_card)

    archived = InternalTools::BoardArchiveTask.new(params: { task_number: @task.number }, session: @session).execute

    assert_equal 0, archived[:exit_code]
    assert_equal true, JSON.parse(archived[:stdout])["archived"] # rubocop:disable Minitest/AssertTruthy
    assert @task.reload.archived?
    activity = BoardActivity.where(board_task: @task, event_type: "task_archived").last
    assert_equal [ @user.id, "agent" ], [ activity.actor_id, activity.actor_type ]

    restored = InternalTools::BoardArchiveTask.new(params: { task_id: @task.id, archived: false }, session: @session).execute

    assert_equal 0, restored[:exit_code]
    assert_equal false, JSON.parse(restored[:stdout])["archived"] # rubocop:disable Minitest/RefuteFalse
    assert_nil @task.reload.archived_at
    assert_equal "agent", BoardActivity.where(board_task: @task, event_type: "task_unarchived").last.actor_type
  end

  test "board_archive_task answers with an error when the session has no user" do
    @session.stubs(:user).returns(nil)

    result = InternalTools::BoardArchiveTask.new(params: { task_id: @task.id }, session: @session).execute

    assert_equal 1, result[:exit_code]
    assert_nil @task.reload.archived_at
  end

  # === board_attach_asset ===

  test "board_attach_asset creates asset from file_path in container" do
    @session.update!(container_id: "test-container-123")

    runtime = mock("runtime")
    runtime.expects(:read_file).with("test-container-123", "/workspace/outputs/screenshot.png")
      .returns("fake-png-binary-content")
    ContainerRuntime.stubs(:build).returns(runtime)

    result = InternalTools::BoardAttachAsset.new(
      params: { task_id: @task.id, file_path: "/workspace/outputs/screenshot.png", name: "qa-desktop.png", tags: [ "qa", "desktop" ] },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    data = JSON.parse(result[:stdout])
    assert_equal "qa-desktop.png", data["name"]
  end

  test "board_attach_asset records the session's user, not the card's assignee" do
    @task.update!(assignee: assignee_on_card)
    @session.update!(container_id: "test-container-123")
    runtime = mock("runtime")
    runtime.expects(:read_file).returns("fake-png-binary-content")
    ContainerRuntime.stubs(:build).returns(runtime)

    result = InternalTools::BoardAttachAsset.new(
      params: { task_id: @task.id, file_path: "/workspace/outputs/shot.png", name: "shot.png" },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    assert_equal @user.id, TaskAsset.find(JSON.parse(result[:stdout])["id"]).author_id
  end

  test "board_attach_asset records the asset_attached activity as an agent's and marks the asset as the agent's" do
    @session.update!(container_id: "test-container-123")
    runtime = mock("runtime")
    runtime.expects(:read_file).returns("fake-png-binary-content")
    ContainerRuntime.stubs(:build).returns(runtime)

    result = InternalTools::BoardAttachAsset.new(
      params: { task_id: @task.id, file_path: "/workspace/outputs/shot.png", name: "shot.png" },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    asset = TaskAsset.find(JSON.parse(result[:stdout])["id"])
    assert_equal %w[agent agent], [ asset.author_type, asset.source ]
    activity = BoardActivity.find_by!(board_task: @task, event_type: "asset_attached")
    assert_equal [ @user.id, "agent" ], [ activity.actor_id, activity.actor_type ]
  end

  test "board_attach_asset answers with an error when the session has no user" do
    @session.update!(container_id: "test-container-123")
    @session.stubs(:user).returns(nil)
    runtime = mock("runtime")
    runtime.expects(:read_file).returns("fake-png-binary-content")
    ContainerRuntime.stubs(:build).returns(runtime)

    result = InternalTools::BoardAttachAsset.new(
      params: { task_id: @task.id, file_path: "/workspace/outputs/shot.png", name: "shot.png" },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_equal 0, @task.task_assets.count
  end

  test "board_attach_asset returns error when file not found in container" do
    @session.update!(container_id: "test-container-123")

    runtime = mock("runtime")
    runtime.expects(:read_file).returns(nil)
    ContainerRuntime.stubs(:build).returns(runtime)

    result = InternalTools::BoardAttachAsset.new(
      params: { task_id: @task.id, file_path: "/workspace/outputs/missing.png", name: "missing.png" },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_match(/File not found/, result[:stderr])
  end

  test "board_attach_asset returns error when no container and file_path used" do
    @session.update!(container_id: nil)

    result = InternalTools::BoardAttachAsset.new(
      params: { task_id: @task.id, file_path: "/workspace/outputs/screenshot.png", name: "screenshot.png" },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_match(/No container/, result[:stderr])
  end

  test "board_attach_asset returns error when file_path missing" do
    result = InternalTools::BoardAttachAsset.new(
      params: { task_id: @task.id, name: "nothing.png" },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_match(/file_path is required/, result[:stderr])
  end

  # === board_manage_tags ===

  test "board_manage_tags adds tag to task" do
    result = InternalTools::BoardManageTags.new(
      params: { action: "add", entity_type: "task", entity_id: @task.id, tag: "urgent" },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    @task.reload
    assert_includes @task.tags, "urgent"
  end

  test "board_manage_tags removes tag from task" do
    @task.update!(tags: [ "frontend", "urgent" ])

    result = InternalTools::BoardManageTags.new(
      params: { action: "remove", entity_type: "task", entity_id: @task.id, tag: "urgent" },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    @task.reload
    assert_not_includes @task.tags, "urgent"
    assert_includes @task.tags, "frontend"
  end

  test "board_manage_tags adds tag to comment" do
    comment = create(:task_comment, board_task: @task, author: @user, body: "Note", tags: [])

    result = InternalTools::BoardManageTags.new(
      params: { action: "add", entity_type: "comment", entity_id: comment.id, tag: "tech_design" },
      session: @session
    ).execute

    assert_equal 0, result[:exit_code]
    comment.reload
    assert_includes comment.tags, "tech_design"
  end

  test "board_manage_tags records a task's tag change as task_updated and a comment's as comment_updated, as an agent's" do
    comment = create(:task_comment, board_task: @task, author: @user, body: "Note", tags: [])

    [ [ "task", @task.id ], [ "comment", comment.id ] ].each do |entity_type, entity_id|
      result = InternalTools::BoardManageTags.new(
        params: { action: "add", entity_type: entity_type, entity_id: entity_id, tag: "urgent" }, session: @session
      ).execute
      assert_equal 0, result[:exit_code]
    end

    activities = BoardActivity.where(board_task: @task).order(:id).pluck(:event_type, :actor_type, :actor_id)
    assert_equal [ [ "task_updated", "agent", @user.id ], [ "comment_updated", "agent", @user.id ] ], activities
  end

  test "board_manage_tags returns error for invalid action" do
    result = InternalTools::BoardManageTags.new(
      params: { action: "delete", entity_type: "task", entity_id: @task.id, tag: "x" },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_includes result[:stderr], "add"
  end

  test "board_manage_tags returns error for invalid entity_type" do
    result = InternalTools::BoardManageTags.new(
      params: { action: "add", entity_type: "board", entity_id: 1, tag: "x" },
      session: @session
    ).execute

    assert_equal 1, result[:exit_code]
    assert_includes result[:stderr], "task"
  end
end
