# frozen_string_literal: true

module PersonalTools
  class AddBoardComment < Base
    tool do
      display_name "Add Board Comment"
      description "Add a comment to a board task. Markdown is supported in the body. Returns the comment's url: " \
                  "a link that opens the task on this comment."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :task_number, type: :integer, description: TASK_NUMBER_PARAM
      param :task_id, type: :integer, description: TASK_ID_PARAM
      param :body, type: :string, required: true,
                   description: "Comment body (markdown supported). #{TaskComments::Mentions::SYNTAX} Ids come from " \
                                "list_project_members and list_project_teams. A mention puts the question in their " \
                                "Inbox and stays open until they reply in its thread."
      param :reply_to, type: :integer,
                       description: "Optional id of a comment on the task (from list_board_comments, or a " \
                                    "question's comment_id from list_mentions): the new comment replies in " \
                                    "that comment's thread. Your reply answers what that thread asked you."
      param :tags, type: :array, description: "Optional comment tags.", items: { type: "string" }
    end

    def execute
      project = find_project!
      authorize!(project.board, :create?, policy: Web::Company::Projects::Board::Task::CommentsPolicy, project: project)
      task = find_task(project.board&.board_tasks)
      return error(task_not_found) unless task

      comment = TaskService.add_comment(
        task: task, params: { body: params[:body], tags: params[:tags] || [], parent_id: params[:reply_to] }, actor: user
      )
      return error("Failed to add comment: #{comment.errors.full_messages.to_sentence}") unless comment.persisted?

      success(id: comment.id, url: TaskCommentLink.url(comment, task: task), task_id: task.id, task_number: task.number,
              parent_id: comment.parent_id, author: user.name, mentions: comment.mentions.map(&:label))
    end
  end
end
