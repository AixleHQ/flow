# frozen_string_literal: true

module PersonalTools
  class UpdateBoardComment < Base
    tool do
      display_name "Update Board Comment"
      description "Replace the body of a comment you wrote on a board task. As in the UI, only your own " \
                  "comment can be edited, and only within 3 hours of posting it."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :task_number, type: :integer, description: TASK_NUMBER_PARAM
      param :task_id, type: :integer, description: TASK_ID_PARAM
      param :comment_id, type: :integer, description: "Comment id (see list_board_comments).", required: true
      param :body, type: :string, required: true,
                   description: "New comment body (markdown supported, @mentions as in add_board_comment). A " \
                                "mention added here is told; one removed is withdrawn."
    end

    def execute
      project = find_project!
      authorize!(project.board, :update?, policy: Web::Company::Projects::Board::Task::CommentsPolicy, project: project)
      task = find_task(project.board&.board_tasks)
      return error(task_not_found) unless task

      comment = task.task_comments.find_by(id: params[:comment_id])
      return error("Comment #{params[:comment_id]} not found on task ##{task.number}") unless comment
      unless comment.editable_by?(user)
        return error("Only your own comment can be edited, within #{TaskComment::EDIT_WINDOW.inspect} of posting it")
      end

      comment = TaskService.update_comment(task: task, comment: comment, params: { body: params[:body] }, actor: user)
      return error("Failed to update comment: #{comment.errors.full_messages.to_sentence}") if comment.errors.any?

      success(id: comment.id, url: TaskCommentLink.url(comment, task: task), task_id: task.id, task_number: task.number,
              body: comment.body, mentions: comment.mentions.reload.map(&:label))
    end
  end
end
