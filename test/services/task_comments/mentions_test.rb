# frozen_string_literal: true

require "test_helper"

class TaskComments::MentionsTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @company = create(:company)
    @owner = create(:user, company: @company, name: "Olga")
    @ana = create(:user, company: @company, name: "Ana Ruiz")
    @sam = create(:user, company: @company, name: "Sam Lee")
    @project = create(:project, company: @company, owner: @owner, name: "Web")
    [ @ana, @sam ].each { |user| @project.add_collaborator(user) }
    @design = create(:project_team, project: @project, name: "Design")
    create(:project_team_member, project_team: @design, user: @sam)
    board = create(:board, project: @project)
    @task = create(:board_task, board: board, board_column: create(:board_column, board: board), title: "Fix login")
  end

  def fan_out(&)
    perform_enqueued_jobs(only: Notifications::FanOutJob, &)
  end

  def comment(body, actor: @owner, reply_to: nil)
    TaskService.add_comment(task: @task, params: { body: body, parent_id: reply_to&.id }, actor: actor)
  end

  def inbox(user) = Notification.where(user: user).order(:id)
  def text(item) = item.kind_definition.title(item).pluck(:text).join
  def ask_ana = "@[Ana Ruiz](user:#{@ana.id})"

  test "a comment asks the people and teams it names, and their Inbox says so" do
    fan_out { comment("#{ask_ana} and @[Design](team:#{@design.id}): **which** provider do we `use`?") }

    item = inbox(@ana).sole
    assert_equal "task.mentioned", item.kind
    assert_equal "Olga asked you on ##{@task.number} Fix login", text(item)
    assert_equal "@Ana Ruiz and @Design: which provider do we use?", item.quote
    assert item.needs_action?
    assert_equal "Answer", item.kind_definition.action_label(item)
    assert_match(/#comment-\d+\z/, item.kind_definition.target_path(item))

    assert_equal "Olga asked your team Design on ##{@task.number} Fix login", text(inbox(@sam).sole)
  end

  test "a name that is not on the project, or the author's own, stays text" do
    outsider = create(:user, company: @company, name: "Kim")
    created = comment("@[Kim](user:#{outsider.id}) @[Olga](user:#{@owner.id}) @[Other](team:999999) hi")

    assert_empty created.mentions
    assert_equal "@Kim @Olga @Other hi", TaskComments::Mentions.plain(created.body)
  end

  test "whoever is asked hears it once, as a question, not also as a new comment" do
    @task.update!(assignee: @ana)

    fan_out { comment("#{ask_ana} can you check?") }

    assert_equal [ "task.mentioned" ], inbox(@ana).pluck(:kind)
  end

  test "the person's reply in the thread answers the question, and the Inbox shows it answered" do
    asked = fan_out { comment("#{ask_ana} which provider?") }
    mention = TaskCommentMention.sole

    fan_out { comment("Google only for now", actor: @ana, reply_to: asked) }

    assert mention.reload.answered?
    assert_equal @ana, mention.resolved_by
    item = inbox(@ana).where(kind: "task.mentioned").sole
    assert item.resolved?
    assert_match(/answered by Ana Ruiz\z/, text(item))
  end

  test "anyone on a team answers what was asked of the team" do
    asked = comment("@[Design](team:#{@design.id}) mockups?")

    comment("Attached them", actor: @sam, reply_to: asked)

    assert asked.mentions.sole.reload.answered?
  end

  test "a reply answers only its own thread, and a new comment answers nothing" do
    budget = comment("#{ask_ana} approve the budget?")
    provider = comment("#{ask_ana} which provider?")

    comment("Unrelated: the deploy is done", actor: @ana)
    comment("Google", actor: @ana, reply_to: provider)

    assert_not budget.mentions.sole.reload.answered?
    assert provider.mentions.sole.reload.answered?
  end

  test "a question asked inside a thread is answered by a reply after it" do
    start = comment("Plan for the release")
    asked = comment("#{ask_ana} can you take the notes?", reply_to: start)

    comment("Yes", actor: @ana, reply_to: asked)

    assert asked.mentions.sole.reload.answered?
  end

  test "someone else's reply, or an agent's under the person's name, answers nothing" do
    asked = comment("#{ask_ana} which provider?")
    comment("I think Google", actor: @sam, reply_to: asked)
    @task.task_comments.create!(body: "Agent summary", author: @ana, author_type: :agent, parent: asked)
    TaskComments::Mentions.answer_by(@task.task_comments.order(:id).last)

    assert_not asked.mentions.sole.reload.answered?
  end

  test "an agent's comment may ask the person whose run it is" do
    agent_comment = @task.task_comments.create!(body: "#{ask_ana} approve the plan?", author: @ana, author_type: :agent)

    fan_out { TaskComments::Mentions.sync(agent_comment, actor: nil, agent_name: "Planner") }

    assert_equal "Planner (agent) asked you on ##{@task.number} Fix login", text(inbox(@ana).sole)
  end

  test "editing a mention out withdraws it, and its Inbox item goes with it" do
    created = fan_out { comment("#{ask_ana} which provider?") }
    assert_equal 1, inbox(@ana).count

    fan_out { TaskService.update_comment(task: @task, comment: created, params: { body: "never mind" }, actor: @owner) }

    assert_empty created.mentions.reload
    assert_empty inbox(@ana)
  end

  test "deleting the comment takes its questions out of the Inbox" do
    created = fan_out { comment("#{ask_ana} which provider?") }

    TaskService.destroy_comment(task: @task, comment: created, actor: @owner)

    assert_empty TaskCommentMention.all
    assert_empty inbox(@ana)
  end

  test "the activity feed shows a mention as the name" do
    comment("#{ask_ana} which provider?")

    assert_equal "@Ana Ruiz which provider?", @task.board_activities.order(:id).last.metadata["preview"]
  end

  test "the list holds the open questions per person, oldest first, with a link to each" do
    first = comment("#{ask_ana} provider?")
    comment("@[Design](team:#{@design.id}) mockups?")
    answered = comment("@[Sam Lee](user:#{@sam.id}) budget?")
    answered.mentions.sole.answer!(by: @owner, resolution: "answered")

    rows = TaskComments::MentionList.new(@project).rows
    assert_equal [ "Ana Ruiz", "Design" ], rows.map { |row| row[:waiting_on][:name] }
    assert_equal first.id, rows.first[:comment_id]
    assert_match(%r{/tasks/#{@task.number}#comment-#{first.id}\z}, rows.first[:url])
    assert_equal "@Ana Ruiz provider?", rows.first[:text]

    assert_equal [ "Design" ], TaskComments::MentionList.new(@project, user_id: @sam.id).rows.map { |r| r[:waiting_on][:name] }
    assert_equal [ "Sam Lee" ], TaskComments::MentionList.new(@project, state: "answered").rows.map { |r| r[:waiting_on][:name] }

    @task.update!(archived_at: Time.current)
    assert_empty TaskComments::MentionList.new(@project).rows
  end

  test "the list holds the questions of every board of the project, and of no other project" do
    board = create(:board, project: @project)
    other = create(:board_task, board_column: create(:board_column, board: board), title: "Pricing")
    TaskService.add_comment(task: other, params: { body: "#{ask_ana} price?" }, actor: @owner)
    comment("#{ask_ana} provider?")
    elsewhere = create(:board_column, board: create(:board, project: create(:project, company: @company, owner: @owner)))
    create(:task_comment, board_task: create(:board_task, board_column: elsewhere)).mentions.create!(user: @ana)

    assert_equal [ other.number, @task.number ].sort, TaskComments::MentionList.new(@project).rows.pluck(:task_number).sort
  end
end
