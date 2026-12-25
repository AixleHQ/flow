# frozen_string_literal: true

require "test_helper"

class TaskServiceTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    @board = create(:board, project: @project)
    @column = create(:board_column, board: @board)
  end

  # A candidate assignee has to clear BoardTask#assignee_is_project_member, so
  # company membership alone is not enough — the project must reach them too.
  # `credential:` mirrors having connected an agent: without one, a run they own
  # would launch a container with nothing to authenticate as.
  def project_member(role: :employee, credential: true)
    user = create(:user)
    create(:company_membership, user: user, company: @company, role: role)
    create(:project_collaborator, project: @project, user: user)
    create(:agent_credential, user: user, company: @company) if credential
    user
  end

  # == create ==

  test "create saves task and records activity" do
    task = TaskService.create(
      project: @board.project,
      params: { title: "New Task", board_column_id: @column.id },
      actor: @user
    )

    assert task.persisted?
    assert_equal "New Task", task.title
    assert BoardActivity.exists?(project: @board.project, event_type: :task_created, board_task: task)
  end

  test "create returns invalid task on validation failure" do
    task = TaskService.create(
      project: @board.project,
      params: { title: nil, board_column_id: @column.id },
      actor: @user
    )

    assert_not task.persisted?
    assert_not BoardActivity.exists?(project: @board.project, event_type: :task_created)
  end

  test "create checks auto-trigger on column with auto binding" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: anything, mode: :non_interactive)
    ).once

    TaskService.create(
      project: @board.project,
      params: { title: "Auto Task", board_column_id: @column.id },
      actor: @user
    )
  end

  # == archive / unarchive ==

  test "archive sets archived_at and records activity" do
    task = create(:board_task, board_column: @column)

    result = TaskService.archive(task: task, actor: @user)

    assert_predicate result, :archived?
    assert_predicate task.reload, :archived?
    assert BoardActivity.exists?(project: @board.project, event_type: :task_archived, board_task: task)
  end

  test "archive is a no-op on an already-archived task" do
    task = create(:board_task, board_column: @column, archived_at: Time.current)

    TaskService.archive(task: task, actor: @user)

    assert_equal 0, BoardActivity.where(project: @board.project, event_type: :task_archived, board_task: task).count
  end

  test "unarchive clears archived_at and records activity" do
    task = create(:board_task, board_column: @column, archived_at: Time.current)

    result = TaskService.unarchive(task: task, actor: @user)

    assert_not result.archived?
    assert_not task.reload.archived?
    assert BoardActivity.exists?(project: @board.project, event_type: :task_unarchived, board_task: task)
  end

  test "unarchive is a no-op on an active task" do
    task = create(:board_task, board_column: @column)

    TaskService.unarchive(task: task, actor: @user)

    assert_equal 0, BoardActivity.where(project: @board.project, event_type: :task_unarchived, board_task: task).count
  end

  # == bulk_action ==

  test "bulk_action looks up active runs in one query, not one per task" do
    create_list(:board_task, 3, board_column: @column)
    tasks = @board.board_tasks

    result = assert_queries_match(/SELECT DISTINCT "workflow_runs"/, count: 1) do
      TaskService.bulk_action(action: :delete, tasks: tasks, actor: @user)
    end

    assert_equal 3, result[:succeeded].size
    assert_empty result[:skipped]
  end

  test "bulk_action unarchives tasks, one with an active run included" do
    tasks = create_list(:board_task, 2, board_column: @column, archived_at: Time.current)
    create(:workflow_run, project: @board.project, user: @user, board_task: tasks.first, state: "running")

    result = TaskService.bulk_action(action: :unarchive, tasks: @board.board_tasks, actor: @user)

    assert_equal tasks.map(&:id).sort, result[:succeeded].sort
    assert_empty result[:skipped]
    assert tasks.none? { |task| task.reload.archived? }
  end

  # == update ==

  test "update saves changes and records activity" do
    task = create(:board_task, board_column: @column, title: "Old")

    result = TaskService.update(task: task, params: { title: "New" }, actor: @user)

    assert_equal "New", result.title
    assert BoardActivity.exists?(project: @board.project, event_type: :task_updated, board_task: task)
  end

  test "update assigns a valid epic parent" do
    epic = create(:board_task, board_column: @column, task_type: :epic)
    task = create(:board_task, board_column: @column, task_type: :story)

    result = TaskService.update(task: task, params: { parent_task_id: epic.id }, actor: @user)

    assert_empty result.errors
    assert_equal epic.id, task.reload.parent_task_id
  end

  test "create and update set field values: update merges, nil clears, a bad value saves nothing" do
    @board.project.board_fields.create!(label: "Start date", field_type: "date")
    @board.project.board_fields.create!(label: "Hours", field_type: "number")
    task = TaskService.create(project: @board.project, params: { title: "T", board_column: @column,
                                                       fields: { "start_date" => "2026-12-20", "hours" => "3" } },
                              actor: @user)
    assert_equal({ "start_date" => "2026-12-20", "hours" => 3 }, task.reload.field_values)

    TaskService.update(task: task, params: { fields: { "hours" => nil } }, actor: @user)
    assert_equal({ "start_date" => "2026-12-20" }, task.reload.field_values)
    activity = BoardActivity.where(board_task: task, event_type: :task_updated).last
    assert_equal [ "Hours" ], BoardActivityChanges.new(activity).labels

    result = TaskService.update(task: task, params: { title: "Renamed", fields: { "start_date" => "soon" } }, actor: @user)
    assert_includes result.errors.full_messages, "Start date (start_date) must be a date written YYYY-MM-DD"
    assert_equal [ "T", { "start_date" => "2026-12-20" } ], task.reload.values_at(:title, :field_values)

    unknown = TaskService.create(project: @board.project, params: { title: "U", board_column: @column, fields: { "nope" => 1 } },
                                 actor: @user)
    assert_not unknown.persisted?
    assert_includes unknown.errors.full_messages, "Unknown field: nope"
  end

  test "update merges into the field values as stored, not as this copy of the task last read them" do
    @board.project.board_fields.create!(label: "Start date", field_type: "date")
    @board.project.board_fields.create!(label: "Hours", field_type: "number")
    task = create(:board_task, board_column: @column)
    stale = BoardTask.find(task.id)

    TaskService.update(task: task, params: { fields: { "hours" => 5 } }, actor: @user)
    TaskService.update(task: stale, params: { fields: { "start_date" => "2026-12-20" } }, actor: @user)

    assert_equal({ "hours" => 5, "start_date" => "2026-12-20" }, task.reload.field_values)
  end

  test "update surfaces validation errors and does not record activity on failure" do
    non_epic = create(:board_task, board_column: @column, task_type: :bug)
    task = create(:board_task, board_column: @column, task_type: :story)

    result = TaskService.update(task: task, params: { parent_task_id: non_epic.id }, actor: @user)

    assert result.errors[:parent_task].present?
    assert_nil task.reload.parent_task_id
    assert_not BoardActivity.exists?(project: @board.project, event_type: :task_updated, board_task: task)
  end

  # A column change arriving as an attribute is still a move: the board's whole
  # transition pipeline (history, activity, auto-trigger) hangs off #move, and
  # board_column_id is a permitted attribute on the task endpoint.
  test "update that changes the column records a transition and a task_moved activity" do
    other = create(:board_column, board: @board, name: "Done")
    task = create(:board_task, board_column: @column)

    assert_difference -> { ColumnTransition.count }, 1 do
      TaskService.update(task: task, params: { board_column_id: other.id }, actor: @user)
    end

    assert_equal other.id, task.reload.board_column_id
    assert BoardActivity.exists?(project: @board.project, event_type: :task_moved, board_task: task)
  end

  test "move records the task_moved activity with the actor_type it was given, human by default" do
    other = create(:board_column, board: @board, name: "Done")
    task = create(:board_task, board_column: @column)

    TaskService.move(task: task, to_column: other, actor: @user, actor_type: :agent)
    TaskService.move(task: task, to_column: @column, actor: @user)

    types = BoardActivity.where(board_task: task, event_type: :task_moved).order(:id).pluck(:actor_type)
    assert_equal %w[agent human], types
  end

  test "update that changes the column fires that column's auto-trigger" do
    other = create(:board_column, board: @board, name: "Done")
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: other, workflow: workflow, trigger_mode: :auto)
    task = create(:board_task, board_column: @column)
    WorkflowService.expects(:enqueue).once.returns(create(:workflow_run, workflow: workflow, project: @project, user: @user))

    TaskService.update(task: task, params: { board_column_id: other.id }, actor: @user)
  end

  test "update that renames and moves in one request logs the rename and the move separately" do
    other = create(:board_column, board: @board, name: "Done")
    task = create(:board_task, board_column: @column, title: "Old")

    TaskService.update(task: task, params: { title: "New", board_column_id: other.id }, actor: @user)

    assert_equal "New", task.reload.title
    assert_equal other.id, task.board_column_id
    assert BoardActivity.exists?(project: @board.project, event_type: :task_updated, board_task: task)
    assert BoardActivity.exists?(project: @board.project, event_type: :task_moved, board_task: task)
  end

  # Re-submitting the form the card is already in must not manufacture a
  # transition — a move is a change of column, not a restatement of one.
  test "update to the column the task is already in records no transition" do
    task = create(:board_task, board_column: @column)

    assert_no_difference -> { ColumnTransition.count } do
      TaskService.update(task: task, params: { board_column_id: @column.id }, actor: @user)
    end
  end

  # The column is resolved on the task's own board, so a foreign id still has to
  # fail validation rather than be quietly dropped on the way to #move.
  test "update to a column on another board is rejected" do
    foreign_column = create(:board_column, board: create(:board, project: create(:project, owner: @user, company: @company)))
    task = create(:board_task, board_column: @column)

    result = TaskService.update(task: task, params: { board_column_id: foreign_column.id }, actor: @user)

    assert result.errors[:board_column].present?
    assert_equal @column.id, task.reload.board_column_id
  end

  # == destroy ==

  test "destroy removes task and records activity" do
    task = create(:board_task, board_column: @column)

    assert_difference -> { BoardTask.count }, -1 do
      TaskService.destroy(task: task, actor: @user)
    end

    assert BoardActivity.exists?(project: @board.project, event_type: :task_deleted)
  end

  # == destroy_comment ==

  test "destroy_comment removes the comment and records a comment_deleted activity" do
    task = create(:board_task, board_column: @column)
    comment = create(:task_comment, board_task: task, author: @user, body: "Typo here", tags: %w[review])

    assert_difference -> { TaskComment.count }, -1 do
      TaskService.destroy_comment(task: task, comment: comment, actor: @user)
    end

    activity = BoardActivity.find_by!(project: @board.project, board_task: task, event_type: :comment_deleted)
    assert_equal @user, activity.actor
    assert_equal({ "tag" => "review", "preview" => "Typo here" }, activity.metadata)
  end

  # == move ==

  test "move changes column and creates transition" do
    task = create(:board_task, board_column: @column, position: 1)
    new_column = create(:board_column, board: @board)

    assert_difference -> { ColumnTransition.count }, 1 do
      TaskService.move(task: task, to_column: new_column, actor: @user)
    end

    task.reload
    assert_equal new_column.id, task.board_column_id
  end

  test "move within same column does not create transition" do
    task = create(:board_task, board_column: @column, position: 1)

    assert_no_difference -> { ColumnTransition.count } do
      TaskService.move(task: task, to_column: @column, position: 2, actor: @user)
    end
  end

  test "move within a column without a position puts the task last" do
    first, second, third = create_list(:board_task, 3, board_column: @column)

    TaskService.move(task: first, to_column: @column, actor: @user)

    assert_equal [ second, third, first ], @column.board_tasks.in_board_order.to_a
  end

  test "move to position 0 puts the task first, again and again" do
    first, second, third = create_list(:board_task, 3, board_column: @column)

    TaskService.move(task: third, to_column: @column, position: 0, actor: @user)
    TaskService.move(task: second, to_column: @column, position: 0, actor: @user)

    assert_equal [ second, third, first ], @column.board_tasks.in_board_order.to_a
  end

  test "move to column with auto binding triggers workflow" do
    workflow = create(:workflow, scope: @project)
    new_column = create(:board_column, board: @board)
    ColumnWorkflowBinding.create!(board_column: new_column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, position: 1)

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: task, mode: :non_interactive)
    ).once

    TaskService.move(task: task, to_column: new_column, actor: @user)
  end

  test "move to column with auto binding triggers workflow even when active run exists" do
    prior_workflow = create(:workflow, scope: @project)
    auto_workflow = create(:workflow, scope: @project)
    new_column = create(:board_column, board: @board)
    ColumnWorkflowBinding.create!(board_column: new_column, workflow: auto_workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, position: 1)
    create(:workflow_run, workflow: prior_workflow, project: @project, user: @user, board_task: task, state: "running")

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: auto_workflow, task: task, mode: :non_interactive)
    ).once

    TaskService.move(task: task, to_column: new_column, actor: @user)
  end

  # == trigger_workflow ==

  test "trigger_workflow starts workflow for manual binding" do
    workflow = create(:workflow, scope: @project)
    binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
    task = create(:board_task, board_column: @column)

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: task, mode: :non_interactive)
    ).returns(create(:workflow_run, workflow: workflow, project: @project, user: @user))
    mock_workflow_execution_start

    result = TaskService.trigger_workflow(task: task, binding: binding, actor: @user)
    assert_kind_of WorkflowRun, result
  end

  test "trigger_workflow hands back why a run was refused, not the unsaved run" do
    workflow = create(:workflow, scope: @project)
    binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
    task = create(:board_task, board_column: @column)

    result = TaskService.trigger_workflow(task: task, binding: binding, actor: @user)

    assert_equal({ error: "No agent credentials. Connect an agent in Profile settings to run workflows." }, result)
    assert_equal 0, WorkflowRun.count
  end

  # == who a launched run belongs to ==
  #
  # run.user is what the run SPENDS (SessionService.create_for_workflow_step reads
  # it for the credential, the runtime and the model), so these assert on the
  # `user:` WorkflowService.start receives.

  test "trigger_workflow gives the run to the task's assignee, not to whoever pressed Run" do
    assignee = project_member
    workflow = create(:workflow, scope: @project)
    binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
    task = create(:board_task, board_column: @column, assignee: assignee)

    WorkflowService.expects(:enqueue).with(has_entries(user: assignee)).returns(build(:workflow_run))

    TaskService.trigger_workflow(task: task, binding: binding, actor: @user)
  end

  test "trigger_workflow records who asked, even when the run belongs to the assignee" do
    assignee = project_member
    workflow = create(:workflow, scope: @project)
    binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
    task = create(:board_task, board_column: @column, assignee: assignee)
    WorkflowService.stubs(:enqueue).returns(build(:workflow_run))

    TaskService.trigger_workflow(task: task, binding: binding, actor: @user)

    event = TriggerEvent.where(board_task_id: task.id).order(:created_at).last
    assert_equal assignee.id, event.actor_id
    assert_equal @user.id, event.data["requested_by_id"]
  end

  test "trigger_workflow falls back to the requester on an unassigned task" do
    workflow = create(:workflow, scope: @project)
    binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
    task = create(:board_task, board_column: @column)

    WorkflowService.expects(:enqueue).with(has_entries(user: @user)).returns(build(:workflow_run))

    TaskService.trigger_workflow(task: task, binding: binding, actor: @user)
  end

  test "trigger_workflow skips an assignee who cannot own runs" do
    viewer = project_member(role: :viewer)
    workflow = create(:workflow, scope: @project)
    binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
    task = create(:board_task, board_column: @column, assignee: viewer)

    # A viewer cannot launch a session at all, so a run must never be attributed
    # to one — it would be work they could not have started themselves.
    WorkflowService.expects(:enqueue).with(has_entries(user: @user)).returns(build(:workflow_run))

    TaskService.trigger_workflow(task: task, binding: binding, actor: @user)
  end

  test "trigger_workflow skips an assignee who has never connected an agent" do
    unconnected = project_member(credential: false)
    workflow = create(:workflow, scope: @project)
    binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
    task = create(:board_task, board_column: @column, assignee: unconnected)

    # Otherwise the fix trades a run on the wrong account for one that dies with
    # "not logged in": a nil credential is silently skipped downstream, never raised.
    WorkflowService.expects(:enqueue).with(has_entries(user: @user)).returns(build(:workflow_run))

    TaskService.trigger_workflow(task: task, binding: binding, actor: @user)
  end

  test "trigger_workflow skips an assignee whose membership was revoked" do
    former = project_member
    workflow = create(:workflow, scope: @project)
    binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
    task = create(:board_task, board_column: @column, assignee: former)
    former.company_memberships.find_by(company: @company).update!(state: "revoked")

    WorkflowService.expects(:enqueue).with(has_entries(user: @user)).returns(build(:workflow_run))

    TaskService.trigger_workflow(task: task, binding: binding, actor: @user)
  end

  test "an auto-trigger from a card move also belongs to the assignee, not the mover" do
    assignee = project_member
    workflow = create(:workflow, scope: @project)
    auto_column = create(:board_column, board: @board)
    ColumnWorkflowBinding.create!(board_column: auto_column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)
    task = create(:board_task, board_column: @column, assignee: assignee)

    WorkflowService.expects(:enqueue).with(has_entries(user: assignee)).returns(build(:workflow_run))

    TaskService.move(task: task, to_column: auto_column, actor: @user)
  end

  test "trigger_workflow returns error for non-manual binding" do
    binding = nil
    task = create(:board_task, board_column: @column)

    result = TaskService.trigger_workflow(task: task, binding: binding, actor: @user)
    assert_equal "No workflow binding on current column", result[:error]
  end

  test "trigger_workflow returns error when active run exists" do
    workflow = create(:workflow, scope: @project)
    binding = ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :manual, cooldown_seconds: 0)
    task = create(:board_task, board_column: @column)
    create(:workflow_run, workflow: workflow, project: @project, user: @user, board_task_id: task.id, state: "running")

    result = TaskService.trigger_workflow(task: task, binding: binding, actor: @user)
    assert_equal "Active workflow run already exists for this task", result[:error]
  end

  # == resolve_gate ==

  test "resolve_gate marks gate as resolved with resolution data" do
    task = create(:board_task, board_column: @column)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "success" })

    gate.reload
    assert gate.resolved?
    assert_equal "success", gate.resolution_data["conclusion"]
    assert_not_nil gate.resolved_at
  end

  test "resolve_gate triggers auto-workflow when all gates resolved" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, assignee: @user)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: task, mode: :non_interactive)
    ).once

    TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "success" })
  end

  test "resolve_gate does not trigger auto-workflow when other pending gates remain" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, assignee: @user)
    gate1 = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )
    task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 2 },
      creator: @user
    )

    WorkflowService.expects(:enqueue).never

    TaskService.resolve_gate(gate: gate1, resolution_data: { conclusion: "success" })
  end

  # == mark_gate_stale ==

  test "mark_gate_stale ends the wait with a reason but never with a passing verdict" do
    task = create(:board_task, board_column: @column)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    TaskService.mark_gate_stale(gate: gate, reason: "PR #1 cannot be read", detail: "404 Not Found")

    gate.reload
    assert gate.stale?
    assert_equal "stale", gate.ci_status
    assert_equal "PR #1 cannot be read", gate.diagnostic_reason
    assert_equal "stale", gate.resolution_data["outcome"]
    assert_equal "404 Not Found", gate.resolution_data["detail"]
    assert_nil gate.conclusion
    assert_nil gate.resolved_at
    assert_not gate.passed?
  end

  test "mark_gate_stale records the escalation on the board activity feed" do
    task = create(:board_task, board_column: @column)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    TaskService.mark_gate_stale(gate: gate, reason: "no CI result after 13 hours")

    activity = BoardActivity.where(event_type: "gate_stale", board_task: task).last
    assert_not_nil activity
    assert_equal "system", activity.actor_type
    assert_equal gate.id, activity.metadata["gate_id"]
  end

  test "mark_gate_stale releases the auto-trigger the gate was holding" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, assignee: @user)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: task, mode: :non_interactive)
    ).once

    TaskService.mark_gate_stale(gate: gate, reason: "run deleted")
  end

  test "mark_gate_stale leaves the auto-trigger held while another gate is pending" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, assignee: @user)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )
    task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 2 },
      creator: @user
    )

    WorkflowService.expects(:enqueue).never

    TaskService.mark_gate_stale(gate: gate, reason: "run deleted")
  end

  test "resolve_gate_by_reconciliation resolves the gate and records the activity" do
    task = create(:board_task, board_column: @column)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    TaskService.resolve_gate_by_reconciliation(
      gate: gate,
      resolution_data: { "conclusion" => "failure", "source" => "reconciliation" }
    )

    gate.reload
    assert gate.resolved?
    assert_equal "failure", gate.conclusion
    assert_equal "failed", gate.ci_status
    activity = BoardActivity.where(event_type: "gate_reconciled", board_task: task).last
    assert_not_nil activity
    assert_equal "failure", activity.metadata["conclusion"]
  end

  # == gate transitions are compare-and-set ==
  #
  # A CI gate has three racing writers: its webhook delivery, the reconciliation
  # sweep, and a retried/overlapping second sweeper. Every terminal transition
  # re-reads `pending` under a row lock, so the first writer wins outright and the
  # losers are no-ops — no overwritten verdict, no duplicate activity row, no
  # second auto-trigger dispatch.

  test "resolve_gate is a no-op on an already resolved gate instead of overwriting its verdict" do
    task = create(:board_task, board_column: @column)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    assert TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "failure" })
    resolved_at = gate.reload.resolved_at

    assert_not TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "success" })

    gate.reload
    assert_equal "failure", gate.conclusion
    assert_equal resolved_at.to_i, gate.resolved_at.to_i
  end

  test "resolve_gate dispatches the auto-trigger once when the same gate is resolved twice" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, assignee: @user)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: task, mode: :non_interactive)
    ).once

    TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "success" })
    TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "success" })
  end

  test "mark_gate_stale refuses to replace a provider verdict with 'we do not know'" do
    task = create(:board_task, board_column: @column)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )
    TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "failure" })

    assert_no_difference -> { BoardActivity.where(event_type: "gate_stale").count } do
      assert_not TaskService.mark_gate_stale(gate: gate, reason: "no CI result after 13 hours")
    end

    gate.reload
    assert gate.resolved?
    assert_equal "failed", gate.ci_status
    assert_equal "failure", gate.conclusion
    assert_nil gate.diagnostic_reason
  end

  test "resolve_gate_by_reconciliation records no second activity when the webhook already won" do
    task = create(:board_task, board_column: @column)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )
    TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "failure" })

    assert_no_difference -> { BoardActivity.where(event_type: "gate_reconciled").count } do
      assert_not TaskService.resolve_gate_by_reconciliation(
        gate: gate,
        resolution_data: { "conclusion" => "success", "source" => "reconciliation" }
      )
    end

    assert_equal "failure", gate.reload.conclusion
  end

  test "mark_gate_stale treats a gate deleted from under it as a lost race, not an error" do
    task = create(:board_task, board_column: @column)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )
    Gate.where(id: gate.id).delete_all

    assert_not TaskService.mark_gate_stale(gate: gate, reason: "run deleted")
  end

  test "remove_gate deletes pending gate" do
    task = create(:board_task, board_column: @column)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    assert_difference -> { Gate.count }, -1 do
      TaskService.remove_gate(gate: gate, actor: @user)
    end
  end

  test "remove_gate triggers auto-workflow when it removes the last pending gate" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, assignee: @user)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: task, mode: :non_interactive)
    ).once

    TaskService.remove_gate(gate: gate, actor: @user)
  end

  # A stale gate stopped blocking the column when it went terminal, so the row
  # left behind is an audit record. Deleting it releases nothing and must not
  # record or dispatch a second column trigger.
  test "remove_gate does not re-trigger the auto-workflow when it deletes a stale gate" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, assignee: @user)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      status: :stale,
      diagnostic_reason: "run deleted",
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    WorkflowService.expects(:enqueue).never

    assert_difference -> { Gate.count }, -1 do
      assert_no_difference -> { TriggerEvent.where(event_type: TriggerEngine::COLUMN_EVENT_TYPE).count } do
        TaskService.remove_gate(gate: gate, actor: @user)
      end
    end
  end

  # The whole lifecycle of the gate the reconciliation sweep gave up on: it is
  # staled (which releases the column) and later cleared by hand. The column
  # workflow must start exactly once across both steps.
  test "remove_gate after mark_gate_stale starts the column workflow exactly once" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, assignee: @user)
    gate = task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: task, mode: :non_interactive)
    ).once

    TaskService.mark_gate_stale(gate: gate, reason: "run deleted")

    assert_no_difference -> { TriggerEvent.where(event_type: TriggerEngine::COLUMN_EVENT_TYPE).count } do
      TaskService.remove_gate(gate: gate, actor: @user)
    end
  end

  # == check_auto_trigger (pending gates guard) ==

  test "check_auto_trigger does not start workflow when task has pending gates" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, assignee: @user)
    task.gates.create!(
      gate_type: :github_checks_completed,
      metadata: { repo_full_name: "org/app", pr_number: 1 },
      creator: @user
    )

    WorkflowService.expects(:enqueue).never

    TaskService.check_auto_trigger(task: task, column: @column, actor: @user)
  end

  test "check_auto_trigger starts workflow when task has no pending gates" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)

    task = create(:board_task, board_column: @column, assignee: @user)

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: task, mode: :non_interactive)
    ).once

    TaskService.check_auto_trigger(task: task, column: @column, actor: @user)
  end

  # Regression: a quota failure used to latch the column off permanently — the
  # next move, and every move after it, silently did nothing until somebody
  # started a successful run by hand. Vendor quotas reset on their own, so the
  # board has to keep firing and let the run report the quota if it is still hit.
  test "check_auto_trigger still starts the workflow after a run failed on quota" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)
    run = create(:workflow_run, :failed, workflow: workflow, project: @project, user: @user)
    run.update_columns(failure_reason: "quota_exceeded")

    task = create(:board_task, board_column: @column, assignee: @user)

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: task, mode: :non_interactive)
    ).once

    TaskService.check_auto_trigger(task: task, column: @column, actor: @user)
  end

  test "check_auto_trigger starts workflow when last run has no quota failure" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)
    create(:workflow_run, :failed, workflow: workflow, project: @project, user: @user)

    task = create(:board_task, board_column: @column, assignee: @user)

    WorkflowService.expects(:enqueue).with(
      has_entries(workflow: workflow, task: task, mode: :non_interactive)
    ).once

    TaskService.check_auto_trigger(task: task, column: @column, actor: @user)
  end

  # == check_auto_trigger (cooldown) ==

  test "the same card entering the column again within the cooldown starts one run" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 30)
    task = create(:board_task, board_column: @column, assignee: @user)

    WorkflowService.expects(:enqueue).with(has_entries(workflow: workflow, task: task)).once

    2.times { TaskService.check_auto_trigger(task: task, column: @column, actor: @user) }
  end

  test "the cooldown is per card: moving several cards at once starts each of them" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 30)
    tasks = create_list(:board_task, 2, board_column: @column, assignee: @user)

    WorkflowService.expects(:enqueue).twice

    tasks.each { |task| TaskService.check_auto_trigger(task: task, column: @column, actor: @user) }
  end

  test "the card starts again once its cooldown has passed" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 30)
    task = create(:board_task, board_column: @column, assignee: @user)

    WorkflowService.expects(:enqueue).twice

    TaskService.check_auto_trigger(task: task, column: @column, actor: @user)
    travel 31.seconds do
      TaskService.check_auto_trigger(task: task, column: @column, actor: @user)
    end
  end

  # == gate routes (on_pass / on_fail) ==

  def bind_auto(column)
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)
    workflow
  end

  def routed_column(name)
    column = create(:board_column, board: @board, name: name)
    [ column, bind_auto(column) ]
  end

  def ci_gate(task, pr: 1, **attrs)
    task.gates.create!(gate_type: :github_checks_completed, metadata: { repo_full_name: "org/app", pr_number: pr },
                       creator: @user, **attrs)
  end

  test "a passed gate with on_pass moves the task, and the column it enters starts its workflow instead of this one" do
    own = bind_auto(@column)
    review_column, review_workflow = routed_column("Code review")
    task = create(:board_task, board_column: @column, assignee: @user)
    gate = ci_gate(task, on_pass_column: review_column)

    WorkflowService.expects(:enqueue).with(has_entries(workflow: own)).never
    WorkflowService.expects(:enqueue).with(has_entries(workflow: review_workflow, task: task, mode: :non_interactive)).once

    TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "success" })

    assert_equal review_column, task.reload.board_column
    transition = ColumnTransition.find_by!(board_task: task)
    assert_equal [ @column, review_column, "gate" ], [ transition.from_column, transition.to_column, transition.actor_type ]
    activity = BoardActivity.find_by!(board_task: task, event_type: "task_moved")
    assert_equal "system", activity.actor_type
    assert_equal({ "from_column" => @column.name, "to_column" => "Code review", "gate_id" => gate.id,
                   "gate_type" => "github_checks_completed", "outcome" => "passed" }, activity.metadata)
    assert_not_nil gate.reload.settled_at
  end

  test "a failed gate with on_fail moves the task there instead of running this column's workflow again" do
    own = bind_auto(@column)
    review_column, review_workflow = routed_column("Code review")
    spec_column, spec_workflow = routed_column("Spec")
    task = create(:board_task, board_column: @column, assignee: @user)
    gate = ci_gate(task, on_pass_column: review_column, on_fail_column: spec_column)

    WorkflowService.expects(:enqueue).with(has_entries(workflow: own)).never
    WorkflowService.expects(:enqueue).with(has_entries(workflow: review_workflow)).never
    WorkflowService.expects(:enqueue).with(has_entries(workflow: spec_workflow, task: task)).once

    TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "failure" })

    assert_equal spec_column, task.reload.board_column
  end

  test "a gate that names no column for its outcome leaves the task and runs this column's workflow again" do
    own = bind_auto(@column)
    review_column, review_workflow = routed_column("Code review")
    unrouted = create(:board_task, board_column: @column, assignee: @user)
    failing = create(:board_task, board_column: @column, assignee: @user)
    here = create(:board_task, board_column: @column, assignee: @user)

    WorkflowService.expects(:enqueue).with(has_entries(workflow: review_workflow)).never
    [ unrouted, failing, here ].each do |task|
      WorkflowService.expects(:enqueue).with(has_entries(workflow: own, task: task)).once
    end

    TaskService.resolve_gate(gate: ci_gate(unrouted), resolution_data: { conclusion: "success" })
    TaskService.resolve_gate(gate: ci_gate(failing, on_pass_column: review_column),
                             resolution_data: { conclusion: "failure" })
    TaskService.resolve_gate(gate: ci_gate(here, on_pass_column: @column), resolution_data: { conclusion: "success" })

    assert_equal [ @column ], [ unrouted, failing, here ].map { |task| task.reload.board_column }.uniq
    assert_not ColumnTransition.exists?
  end

  test "with several gates the task acts once the last one ends, and a failure outweighs a pass" do
    own = bind_auto(@column)
    review_column, review_workflow = routed_column("Code review")
    task = create(:board_task, board_column: @column, assignee: @user)
    checks = ci_gate(task, pr: 1, on_pass_column: review_column)
    second = ci_gate(task, pr: 2, on_pass_column: review_column)

    WorkflowService.expects(:enqueue).with(has_entries(workflow: review_workflow)).never
    WorkflowService.expects(:enqueue).with(has_entries(workflow: own, task: task)).once

    TaskService.resolve_gate(gate: checks, resolution_data: { conclusion: "failure" })
    assert_nil checks.reload.settled_at

    TaskService.resolve_gate(gate: second, resolution_data: { conclusion: "success" })
    assert_equal @column, task.reload.board_column
    assert_equal 2, task.gates.where.not(settled_at: nil).count
  end

  test "a gate the task already acted on does not count against the next one" do
    own = bind_auto(@column)
    review_column, review_workflow = routed_column("Code review")
    task = create(:board_task, board_column: @column, assignee: @user)

    WorkflowService.expects(:enqueue).with(has_entries(workflow: own, task: task)).once
    WorkflowService.expects(:enqueue).with(has_entries(workflow: review_workflow, task: task)).once

    TaskService.resolve_gate(gate: ci_gate(task, on_pass_column: review_column), resolution_data: { conclusion: "failure" })
    TaskService.resolve_gate(gate: ci_gate(task, on_pass_column: review_column), resolution_data: { conclusion: "success" })

    assert_equal review_column, task.reload.board_column
  end

  test "a stale gate takes its on_fail route" do
    bind_auto(@column)
    spec_column, spec_workflow = routed_column("Spec")
    task = create(:board_task, board_column: @column, assignee: @user)
    gate = ci_gate(task, on_fail_column: spec_column)

    WorkflowService.expects(:enqueue).with(has_entries(workflow: spec_workflow, task: task)).once

    TaskService.mark_gate_stale(gate: gate, reason: "run deleted")

    assert_equal spec_column, task.reload.board_column
  end

  test "removing the last pending gate acts on the gates that ended before it" do
    own = bind_auto(@column)
    review_column, review_workflow = routed_column("Code review")
    task = create(:board_task, board_column: @column, assignee: @user)
    passed = ci_gate(task, pr: 1, on_pass_column: review_column)
    pending = ci_gate(task, pr: 2)

    WorkflowService.expects(:enqueue).with(has_entries(workflow: own)).never
    WorkflowService.expects(:enqueue).with(has_entries(workflow: review_workflow, task: task)).once

    TaskService.resolve_gate(gate: passed, resolution_data: { conclusion: "success" })
    TaskService.remove_gate(gate: pending, actor: @user)

    assert_equal review_column, task.reload.board_column
  end

  test "a gate set by a draft's test run moves the task but starts no workflow" do
    bind_auto(@column)
    review_column, = routed_column("Code review")
    task = create(:board_task, board_column: @column, assignee: @user)
    gate = task.gates.create!(gate_type: :github_checks_completed, creator: @user, on_pass_column: review_column,
                              metadata: { repo_full_name: "org/app", pr_number: 1, draft_test: true })

    WorkflowService.expects(:enqueue).never

    TaskService.resolve_gate(gate: gate, resolution_data: { conclusion: "success" })

    assert_equal review_column, task.reload.board_column
  end

  # == agent actor ==

  test "create, update, add_comment and add_asset record the actor_type they were given, human by default" do
    task = TaskService.create(project: @board.project, params: { title: "By agent", board_column_id: @column.id },
                              actor: @user, actor_type: :agent, agent_name: "Coder")
    TaskService.update(task: task, params: { title: "Renamed by agent" }, actor: @user, actor_type: :agent, agent_name: "Coder")
    TaskService.update(task: task, params: { title: "Renamed by person" }, actor: @user)
    TaskService.add_comment(task: task, params: { body: "Agent note" }, actor: @user, actor_type: :agent, agent_name: "Coder")
    TaskService.add_asset(task: task, params: { name: "agent.txt" }, actor: @user, actor_type: :agent)

    activities = BoardActivity.where(board_task: task).order(:id).pluck(:event_type, :actor_type, :actor_id)
    assert_equal [ [ "task_created", "agent", @user.id ], [ "task_updated", "agent", @user.id ],
                   [ "task_updated", "human", @user.id ], [ "comment_added", "agent", @user.id ],
                   [ "asset_attached", "agent", @user.id ] ], activities
    assert_equal @user, task.created_by
  end

  test "add_comment as an agent writes the comment as the agent's" do
    task = create(:board_task, board_column: @column)

    comment = TaskService.add_comment(task: task, params: { body: "Done" }, actor: @user, actor_type: :agent, agent_name: "Coder")

    assert_equal [ "agent", @user.id ], [ comment.author_type, comment.author_id ]
  end

  test "add_asset as an agent marks the asset as the agent's, while a person's stays an upload" do
    task = create(:board_task, board_column: @column)

    agents = TaskService.add_asset(task: task, params: { name: "report.md" }, actor: @user, actor_type: :agent)
    persons = TaskService.add_asset(task: task, params: { name: "notes.md" }, actor: @user)

    assert_equal %w[agent agent], [ agents.author_type, agents.source ]
    assert_equal %w[human upload], [ persons.author_type, persons.source ]
  end

  test "an agent's create, update or comment without an agent_name raises before it writes anything" do
    task = create(:board_task, board_column: @column, title: "Kept")

    assert_no_difference [ -> { BoardTask.count }, -> { TaskComment.count }, -> { BoardActivity.count } ] do
      assert_raises(ArgumentError) do
        TaskService.create(project: @board.project, params: { title: "X", board_column_id: @column.id }, actor: @user, actor_type: :agent)
      end
      assert_raises(ArgumentError) { TaskService.update(task: task, params: { title: "Y" }, actor: @user, actor_type: :agent) }
      assert_raises(ArgumentError) { TaskService.add_comment(task: task, params: { body: "Z" }, actor: @user, actor_type: :agent) }
    end
    assert_equal "Kept", task.reload.title
  end

  test "create with start_column_workflow false starts no workflow in an auto column" do
    workflow = create(:workflow, scope: @project)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)
    WorkflowService.expects(:enqueue).never

    task = assert_no_difference(-> { TriggerEvent.count }) do
      TaskService.create(project: @board.project, params: { title: "Draft's card", board_column_id: @column.id },
                         actor: @user, start_column_workflow: false)
    end

    assert task.persisted?
  end

  # == change_tag ==

  test "change_tag adds and removes a task's tag and records each change as task_updated" do
    task = create(:board_task, board_column: @column, tags: %w[backend])

    TaskService.change_tag(entity: task, tag: "urgent", action: "add", actor: @user, actor_type: :agent)
    TaskService.change_tag(entity: task, tag: "backend", action: "remove", actor: @user)

    assert_equal %w[urgent], task.reload.tags
    activities = BoardActivity.where(board_task: task, event_type: :task_updated).order(:id)
    assert_equal %w[agent human], activities.map(&:actor_type)
    assert_equal [ { "tags" => [ %w[backend], %w[backend urgent] ] }, { "tags" => [ %w[backend urgent], %w[urgent] ] } ],
                 activities.map { |activity| activity.metadata["changes"] }
  end

  test "change_tag on a comment records comment_updated" do
    task = create(:board_task, board_column: @column)
    comment = create(:task_comment, board_task: task, author: @user, body: "Design", tags: [])

    TaskService.change_tag(entity: comment, tag: "tech_design", action: "add", actor: @user, actor_type: :agent)

    assert_equal %w[tech_design], comment.reload.tags
    activity = BoardActivity.find_by!(board_task: task, event_type: :comment_updated)
    assert_equal [ "agent", { "tag" => "tech_design", "preview" => "Design" } ], [ activity.actor_type, activity.metadata ]
  end

  test "change_tag that changes nothing records no activity" do
    task = create(:board_task, board_column: @column, tags: %w[urgent])

    assert_no_difference -> { BoardActivity.count } do
      TaskService.change_tag(entity: task, tag: "urgent", action: "add", actor: @user)
      TaskService.change_tag(entity: task, tag: "absent", action: "remove", actor: @user)
    end
  end

  test "change_tag adds to the tags as stored, not as this copy of the task last read them" do
    task = create(:board_task, board_column: @column, tags: [])
    stale = BoardTask.find(task.id)

    TaskService.change_tag(entity: task, tag: "first", action: "add", actor: @user)
    TaskService.change_tag(entity: stale, tag: "second", action: "add", actor: @user)

    assert_equal %w[first second], task.reload.tags
  end
end
