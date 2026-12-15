# frozen_string_literal: true

module PersonalTools
  class ListMentions < Base
    tool do
      display_name "List Mentions"
      description "List the questions a project's task comments ask with @mentions, oldest first: who each one " \
                  "waits on (a person or a team), the task, who asked and when, the comment's text and its url. " \
                  "Open ones by default; for a status report of open questions per person. Archived tasks are " \
                  "left out."
      audience :user
      tags :board
      read_only
      param :project_id, type: :integer, description: "Project id.", required: true
      param :state, type: :string, enum: TaskComments::MentionList::STATES,
                    description: "open (default): not answered yet; answered; or all."
      param :user_id, type: :integer,
                      description: "Only the questions waiting on this person, asked of them or of a team they " \
                                   "are on (ids from list_project_members)."
      param :team_id, type: :integer, description: "Only the questions asked of this team (from list_project_teams)."
      param :task_number, type: :integer, description: "Only the questions on this task: its #N on the board."
      param :limit, type: :integer,
                    description: "At most this many (default #{TaskComments::MentionList::LIMIT}, " \
                                 "cap #{TaskComments::MentionList::MAX_LIMIT})."
    end

    def execute
      project = find_project!
      authorize!(project.board, :index?, policy: Web::Company::Projects::Board::Task::CommentsPolicy, project: project)
      board = project.board
      return error("Project #{project.id} has no board") unless board

      task = nil
      if params[:task_number].present?
        task = find_task(board.board_tasks)
        return error(task_not_found) unless task
      end
      rows = TaskComments::MentionList.new(board, state: params[:state], user_id: params[:user_id].presence,
                                                  team_id: params[:team_id].presence, task: task,
                                                  limit: params[:limit]).rows
      success(project_id: project.id, mentions: rows)
    end
  end
end
