# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        module Task
          # Marks a question a comment asked as answered (docs/design/task-comment-mentions.md).
          class MentionsController < Task::ApplicationController
            def update
              mention = TaskCommentMention.of_task(current_task).find(params[:id])
              unless mention.answerable_by?(current_user)
                return render_json_error(:forbidden, "not_authorized",
                                      "Only the person asked, their team or the asker can mark it answered")
              end

              mention.answer!(by: current_user, resolution: "answered")
              current_task.touch
              render json: TaskCommentMentionResource.new(mention.reload).to_h
            end
          end
        end
      end
    end
  end
end
