# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        module Task
          class CommentsController < Task::ApplicationController
            def index
              comments = current_task.task_comments.with_details.order(created_at: :desc)
              render json: comments.map { |c| TaskCommentResource.new(c).to_h }
            end

            def create
              comment = TaskService.add_comment(task: current_task, params: comment_params, actor: current_user)
              unless comment.persisted?
                return render_record_errors(comment, status: :unprocessable_content, legacy_as: :error)
              end

              render json: TaskCommentResource.new(comment).to_h, status: :created
            end

            def update
              comment = current_task.task_comments.find(params[:id])
              # update? and destroy? (the policy) are plain project-writes; the
              # record-level rules — own comment, human-authored, younger than
              # TaskComment::EDIT_WINDOW — live in the actions because the authorize-by-default
              # path hands the policy a symbol, not the record (see AuthorizationConcern).
              return user_not_authorized unless comment.editable_by?(current_user)

              comment = TaskService.update_comment(
                task: current_task, comment: comment, params: comment_params.slice(:body), actor: current_user
              )
              render json: TaskCommentResource.new(comment).to_h
            end

            def destroy
              comment = current_task.task_comments.find(params[:id])
              return user_not_authorized unless comment.deletable_by?(current_user)
              if comment.replies.exists?
                return render_refusal(:unprocessable_content, "comment_has_replies",
                                      "A comment with replies cannot be deleted. Edit it instead.")
              end

              TaskService.destroy_comment(task: current_task, comment: comment, actor: current_user)
              head :no_content
            end

            private

            def comment_params
              params.require(:task_comment).permit(:body, :parent_id, tags: [])
            end
          end
        end
      end
    end
  end
end
