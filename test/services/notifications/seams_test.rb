# frozen_string_literal: true

require "test_helper"

# Where the product publishes: each seam, driven the way the product drives it, and the
# Inbox items it leaves behind.
class Notifications::SeamsTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @company = create(:company)
    @owner = create(:user, company: @company, name: "Olga")
    @teammate = create(:user, company: @company, name: "Tom")
    @project = create(:project, company: @company, owner: @owner, name: "Web")
    @project.add_collaborator(@teammate)
    @workflow = create(:workflow, scope: @project, name: "Deploy")
    @step = create(:step, workflow: @workflow, name: "Review")
    TemporalService.stubs(:send_signal).returns(ok: true)
  end

  def fan_out(&)
    perform_enqueued_jobs(only: Notifications::FanOutJob, &)
  end

  def inbox(user) = Notification.where(user: user).order(:id)
  def text(item) = item.kind_definition.title(item).pluck(:text).join

  def running_run(**attributes)
    create(:workflow_run, :running, workflow: @workflow, project: @project, user: @owner, **attributes)
  end

  # == Runs ==

  test "a run that fails or finishes tells its owner, under the kind for how it was started" do
    fan_out do
      running_run(source: :web).fail!
      running_run(source: :trigger).fail!
      running_run(source: :web).complete!
      running_run(source: :trigger).complete!
    end

    assert_equal [ "run.failed.mine", "run.failed.trigger", "run.finished.mine" ], inbox(@owner).pluck(:kind)
  end

  test "a run someone else cancels tells its owner who did, and one the owner cancels tells nobody" do
    others = running_run
    own = running_run

    fan_out do
      WorkflowService.cancel(run: others, by: @teammate)
      WorkflowService.cancel(run: own, by: @owner)
    end

    item = inbox(@owner).sole
    assert_equal others, item.subject
    assert_equal "Tom cancelled your run ##{others.id} of Deploy", text(item)
  end

  test "a run someone else cancels tells its owner even when the workflow cancels it first" do
    others = running_run
    reacted = false
    TemporalService.stubs(:send_signal).with do |_id, name, *|
      if name == "workflow_cancelled" && !reacted
        reacted = true
        WorkflowService.cancel(run: WorkflowRun.find(others.id))
      end
      true
    end.returns(ok: true)

    fan_out { WorkflowService.cancel(run: others, by: @teammate) }

    item = inbox(@owner).sole
    assert_equal others, item.subject
    assert_equal "Tom cancelled your run ##{others.id} of Deploy", text(item)
    assert_equal "cancelled", others.reload.state
  end

  test "a skipped step's decision request says who skipped it" do
    the_run = running_run
    step_run = create(:step_run, :running, workflow_run: the_run, step: @step)
    fan_out { Notifications.publish("step.awaiting_decision", subject: step_run, project: @project) }
    assert inbox(@owner).sole.needs_action?

    WorkflowService.skip_step(step_run: step_run, by: @teammate)

    item = inbox(@owner).sole
    assert_not item.needs_action?
    assert_equal "Step Review in Deploy was skipped by Tom", text(item)
  end

  test "a step that ends any other way no longer waits for a decision" do
    step_run = create(:step_run, :running, workflow_run: running_run, step: @step)
    fan_out { Notifications.publish("step.awaiting_decision", subject: step_run, project: @project) }

    step_run.mark_completed!

    item = inbox(@owner).sole
    assert item.resolved?
    assert_equal "Step Review in Deploy no longer needs you", text(item)
  end

  test "a run paused on a login is resolved when it resumes" do
    the_run = running_run
    the_run.pause!
    fan_out { Notifications.publish("run.paused_on_login", subject: the_run, project: @project, agent_name: "Codex") }

    the_run.resume!

    assert inbox(@owner).sole.resolved?
  end

  test "a run handed to a teammate tells both of them" do
    team = create(:project_team, project: @project)
    the_run = running_run(team: team)

    fan_out do
      Notifications.publish("run.handed_off", subject: the_run, project: @project, previous_user_id: @owner.id,
                                              new_user_id: @teammate.id, reason: "after a quota stop")
    end

    assert_equal "Run ##{the_run.id} of Deploy moved to Tom: after a quota stop", text(inbox(@owner).sole)
    assert_equal "Run ##{the_run.id} of Deploy moved to you from Olga", text(inbox(@teammate).sole)
  end

  # == Tasks ==

  def board_task(**attributes)
    column = @project.board_columns.first || create(:board_column, board: create(:board, project: @project))
    create(:board_task, board_column: column, title: "Fix login", **attributes)
  end

  test "a task created through TaskService records who created it and tells the person it is assigned to" do
    column = create(:board_column, board: create(:board, project: @project))

    task = fan_out do
      TaskService.create(project: @project, params: { title: "Fix login", board_column_id: column.id,
                                                      assignee_id: @teammate.id }, actor: @owner)
    end

    assert_equal @owner, task.created_by
    assert_equal "Olga assigned you ##{task.number} Fix login", text(inbox(@teammate).sole)
    assert_empty inbox(@owner)
  end

  test "reassigning a task tells the new assignee, and a team assignment tells every member" do
    task = board_task
    team = create(:project_team, project: @project)
    create(:project_team_member, project_team: team, user: @owner)
    create(:project_team_member, project_team: team, user: @teammate)

    fan_out do
      TaskService.update(task: task, params: { assignee_id: @teammate.id }, actor: @owner)
      TaskService.update(task: task, params: { title: "Fix login fast" }, actor: @owner)
      TaskService.bulk_action(action: :set_assignee, tasks: BoardTask.where(id: task.id), actor: @owner,
                              extra_params: { assignee_id: nil, assignee_team_id: team.id })
    end

    assert_empty inbox(@owner)
    assert_equal [ "task.assigned", "task.assigned" ], inbox(@teammate).pluck(:kind)
    assert_match(/assigned your team/, text(inbox(@teammate).last))
  end

  test "a comment reaches the assignee, the creator and earlier commenters, not its author" do
    commenter = create(:user, company: @company)
    @project.add_collaborator(commenter)
    task = board_task(assignee: @teammate, created_by: @owner)
    create(:task_comment, board_task: task, author: commenter)

    fan_out { TaskService.add_comment(task: task, params: { body: "Looks done to me" }, actor: @teammate) }

    [ @owner, commenter ].each do |user|
      item = inbox(user).sole
      assert_equal "Tom commented on ##{task.number} Fix login", text(item)
      assert_equal "Looks done to me", item.kind_definition.quote(item)
    end
    assert_empty inbox(@teammate)
  end

  test "comments on one task collapse while unread" do
    task = board_task(assignee: @teammate)

    fan_out do
      2.times { |n| TaskService.add_comment(task: task, params: { body: "note #{n}" }, actor: @owner) }
    end

    item = inbox(@teammate).sole
    assert_equal 2, item.count
    assert_equal "2 new comments on ##{task.number} Fix login", text(item)
  end

  test "a repeat for several people bumps their open items in one read and one write" do
    creator = create(:user, company: @company)
    @project.add_collaborator(creator)
    task = board_task(assignee: @teammate, created_by: creator)
    fan_out { TaskService.add_comment(task: task, params: { body: "first" }, actor: @owner) }

    assert_queries_match(/"notifications"\."group_key" = /, count: 1) do
      assert_queries_match(/UPDATE "notifications"/, count: 1) do
        fan_out { TaskService.add_comment(task: task, params: { body: "second" }, actor: @owner) }
      end
    end

    [ @teammate, creator ].each do |user|
      item = inbox(user).sole
      assert_equal [ 2, "second" ], [ item.count, item.quote ]
    end
  end

  test "a first item for several people does not read each person separately" do
    commenter = create(:user, company: @company)
    @project.add_collaborator(commenter)
    task = board_task(assignee: @teammate, created_by: @owner)
    create(:task_comment, board_task: task, author: commenter)
    comment = create(:task_comment, board_task: task, author: @owner, author_type: :agent)

    assert_no_queries_match(/FROM "users" WHERE "users"\."id" = \$1 LIMIT/) do
      fan_out { Notifications.publish("task.commented", subject: task, project: @project, comment_id: comment.id) }
    end

    [ @teammate, @owner, commenter ].each { |user| assert_equal 1, inbox(user).count }
  end

  test "deleting a task takes what the Inbox said about it out of every Inbox" do
    task = board_task(assignee: @teammate, created_by: @owner)
    kept = create(:board_task, board_column: task.board_column, title: "Ship it")
    fan_out do
      TaskService.add_comment(task: task, params: { body: "Done?" }, actor: @teammate)
      TaskService.add_comment(task: task, params: { body: "Not yet" }, actor: @owner)
      TaskService.update(task: kept, params: { assignee_id: @teammate.id }, actor: @owner)
    end
    assert_equal 1, inbox(@owner).count

    TaskService.destroy(task: task, actor: @owner)

    assert_empty inbox(@owner)
    assert_equal [ kept ], inbox(@teammate).map(&:subject)
  end

  # == Teams, memberships, credentials ==

  test "a person added to a team hears who added them" do
    fan_out do
      ProjectTeams::Management.new(project: @project, actor: @owner).create!(name: "On call", member_ids: [ @teammate.id ])
    end

    assert_equal "Olga added you to team On call", text(inbox(@teammate).sole)
  end

  test "a domain join request reaches every admin and closes for all once answered" do
    admin = create(:user, company: @company, membership_role: "admin")
    other_admin = create(:user, company: @company, membership_role: "admin")
    applicant = create(:user, name: "Ann")

    membership = fan_out { applicant.company_memberships.create!(company: @company, role: "employee", state: "invited") }
    assert_equal [ true, true ], [ admin, other_admin ].map { |user| inbox(user).sole.needs_action? }

    membership.aasm(:state).fire!(:accept)

    [ admin, other_admin ].each { |user| assert_match(/was approved\z/, text(inbox(user).sole)) }
  end

  test "a changed role reaches the member" do
    membership = @teammate.company_memberships.find_by!(company: @company)

    fan_out { membership.update!(role: "admin") }

    assert_equal "Your role in #{@company.name} is now Admin", text(inbox(@teammate).sole)
  end

  test "an agent login that can no longer be renewed asks its owner to sign in, until it works again" do
    credential = create(:agent_credential, user: @owner, company: @company)

    fan_out { credential.mark_refresh_error!("invalid_grant", permanent: true) }
    assert inbox(@owner).sole.needs_action?

    credential.clear_refresh_error!
    assert_match(/login works again\z/, text(inbox(@owner).sole))
  end

  # == Reviews ==

  def review_session(mode, task: nil)
    session = create(:terminal_session, :agent_session, :running, user: @owner, project: @project, mode: mode,
                                                                  initial_prompt: "go")
    create(:step_run, :running, workflow_run: running_run(board_task: task), step: @step, terminal_session: session)
    session.reload
  end

  def open_review(mode, task: nil)
    page = create(:page, :published, project: @project, title: "Launch plan")
    Pages::Reviews.open!(page: page, session: review_session(mode, task: task))
  end

  def review_by(user, review, verdict: "none", name: "Pat")
    Pages::Reviews.submit!(review: review, reviewer_name: name, verdict: verdict, note: "Numbers look off",
                           notes: [], via: "page", user: user)
  end

  test "a gated review asks the task's assignee and the run's owner, and says who approved it" do
    task = board_task(assignee: @teammate)

    review = fan_out { open_review("non_interactive", task: task) }

    [ @owner, @teammate ].each do |person|
      item = inbox(person).sole
      assert item.needs_action?
      assert_equal "Review Launch plan for ##{task.number} Fix login", text(item)
      assert_equal [ "Review", "/company/#{@company.slug}/projects/#{@project.id}/reviews/#{review.id}" ],
                   [ item.kind_definition.action_label(item), item.kind_definition.target_path(item) ]
    end

    fan_out { review_by(@teammate, review, verdict: "looks_good") }

    assert_equal "Launch plan for ##{task.number} Fix login was approved by Tom",
                 text(inbox(@teammate).sole.reload)
    requested, feedback = inbox(@owner).to_a
    assert requested.resolved?
    assert_equal [ "Tom reviewed Launch plan: looks good", "Numbers look off" ],
                 [ text(feedback), feedback.kind_definition.quote(feedback) ]
  end

  test "a review request reaches a person who muted the project, and says when changes were requested" do
    NotificationProjectMute.create!(user: @owner, project: @project)

    review = fan_out { open_review("non_interactive", task: board_task) }
    fan_out { review_by(@teammate, review, verdict: "needs_changes") }

    item = inbox(@owner).sole
    assert_equal "review.requested", item.kind
    assert_match(/: changes requested by Tom\z/, text(item))
  end

  test "an interactive review asks nobody; feedback from others reaches the person who asked and collapses" do
    review = fan_out { open_review("interactive") }
    assert_empty Notification.all

    fan_out { review_by(nil, review) }
    assert_equal "Pat (unverified) reviewed Launch plan", text(inbox(@owner).sole)

    fan_out do
      review_by(nil, review, name: "Sam")
      review_by(@owner, review)
    end
    assert_equal "2 new reviews on Launch plan", text(inbox(@owner).sole.reload)
  end

  # == Reading ==

  test "opening a run reads what the Inbox said about it and its steps" do
    the_run = running_run
    step_run = create(:step_run, :running, workflow_run: the_run, step: @step)
    other = create(:notification, user: @owner, company: @company)
    fan_out do
      Notifications.publish("step.awaiting_decision", subject: step_run, project: @project)
      Notifications.publish("run.quota_exceeded", subject: the_run, project: @project, step_name: "Review")
    end

    Notifications.mark_read(@owner, the_run, *the_run.step_runs)

    assert_equal [ false, false, true ], inbox(@owner).map(&:unread?).values_at(1, 2, 0)
    assert other.reload.unread?
  end
end
