# frozen_string_literal: true

module TaskComments
  # The questions a project's comments ask (docs/design/task-comment-mentions.md): who each one
  # waits on and a link to it, oldest first, for a status report such as "open questions per
  # person". Archived tasks are left out, as on the board.
  class MentionList
    STATES = %w[open answered all].freeze
    LIMIT = 100
    MAX_LIMIT = 200

    # `user_id` keeps the questions waiting on that person, asked of them or of a team they are on.
    def initialize(project, state: nil, user_id: nil, team_id: nil, task: nil, limit: nil)
      @project = project
      @state = STATES.include?(state) ? state : "open"
      @user_id = user_id
      @team_id = team_id
      @task = task
      @limit = (limit.presence || LIMIT).to_i.clamp(1, MAX_LIMIT)
    end

    def rows
      scope.includes(:user, :project_team, :resolved_by, task_comment: [ :author, { board_task: :board_column } ])
           .order("task_comments.created_at ASC, task_comment_mentions.id ASC").limit(@limit).map { |m| row(m) }
    end

    private

    def scope
      scope = TaskCommentMention.joins(task_comment: :board_task)
                                .where(board_tasks: { project_id: @project.id, archived_at: nil })
      scope = scope.unanswered if @state == "open"
      scope = scope.answered if @state == "answered"
      scope = scope.waiting_on(@user_id) if @user_id
      scope = scope.where(project_team_id: @team_id) if @team_id
      scope = scope.where(task_comments: { board_task_id: @task.id }) if @task
      scope
    end

    def row(mention)
      comment = mention.task_comment
      task = comment.board_task
      {
        id: mention.id,
        waiting_on: { kind: mention.team? ? "team" : "user", id: mention.project_team_id || mention.user_id,
                      name: mention.label },
        task_number: task.number, task_title: task.title, column: task.board_column&.name,
        comment_id: comment.id, url: TaskCommentLink.url(comment, task: task),
        asked_by: comment.author&.name, asked_by_agent: comment.author_type.agent?, asked_at: comment.created_at,
        text: Mentions.plain(comment.body).squish.truncate(300),
        answered_at: mention.resolved_at, answered_by: mention.answered_by_name
      }
    end
  end
end
