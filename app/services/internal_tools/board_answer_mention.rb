# frozen_string_literal: true

module InternalTools
  class BoardAnswerMention < Base
    tool do
      display_name "Board Answer Mention"
      description "Mark a question a task comment asked with an @mention as answered, for one answered outside " \
                  "the task (in Slack, say): it leaves the Inbox of the person or team asked, and " \
                  "board_list_mentions reports it answered by you. Mention ids come from board_list_mentions or " \
                  "board_get_comments. A comment you add does not answer a question; this does."
      tags :board
      input_schema({
        type: "object",
        required: %w[mention_id],
        properties: {
          mention_id: {
            type: "integer",
            description: "The mention's id."
          }
        }
      })
    end

    def execute
      require_workflow_context!
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      mention = TaskCommentMention.of_project(project).find_by(id: params[:mention_id])
      return error("Mention #{params[:mention_id]} not found in this project") unless mention
      return error("Mention #{mention.id} was already answered by #{mention.answered_by_name}") if mention.answered?

      author = session_user
      return error("Cannot determine who answers") unless author

      mention.answer!(by: author, resolution: "answered", agent_name: agent_label)
      mention.task_comment.board_task.touch
      row = TaskComments::MentionList.new(project, state: "all", task: mention.task_comment.board_task).rows
                                     .find { |r| r[:id] == mention.id }
      success({ mention: row }.to_json)
    end
  end
end
