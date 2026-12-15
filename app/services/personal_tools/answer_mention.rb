# frozen_string_literal: true

module PersonalTools
  class AnswerMention < Base
    tool do
      display_name "Answer Mention"
      description "Mark a question a task comment asked with an @mention as answered, as the task's Mark answered " \
                  "button does: for one answered outside the task (in Slack, say). Allowed to the person asked, " \
                  "anyone on the team asked, and whoever asked. Mention ids come from list_mentions or " \
                  "list_board_comments. A comment you add on the task answers your own open questions there " \
                  "without this."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :mention_id, type: :integer, description: "The mention's id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project.board, :update?, policy: Api::V1::Projects::Board::Task::MentionsPolicy, project: project)
      board = project.board
      return error("Project #{project.id} has no board") unless board

      mention = TaskCommentMention.of_board(board).find_by(id: params[:mention_id])
      return error("Mention #{params[:mention_id]} not found in project #{project.id}") unless mention
      return error("Mention #{mention.id} was already answered by #{mention.answered_by_name}") if mention.answered?
      unless mention.answerable_by?(user)
        return error("Only the person asked, their team or the asker can mark mention #{mention.id} answered")
      end

      mention.answer!(by: user, resolution: "answered")
      task = mention.task_comment.board_task
      task.touch
      row = TaskComments::MentionList.new(board, state: "all", task: task).rows.find { |r| r[:id] == mention.id }
      success(project_id: project.id, mention: row)
    end
  end
end
