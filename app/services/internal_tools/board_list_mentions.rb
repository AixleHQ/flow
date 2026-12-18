# frozen_string_literal: true

module InternalTools
  class BoardListMentions < Base
    tool do
      display_name "Board List Mentions"
      description "List the questions this project's task comments ask with @mentions, oldest first: who each one " \
                  "waits on (a person or a team), the task, who asked and when, the comment's text and its url. " \
                  "Open ones by default; for a status report of open questions per person. Archived tasks are " \
                  "left out."
      tags :board
      read_only
      input_schema({
        type: "object",
        required: [],
        properties: {
          state: {
            enum: TaskComments::MentionList::STATES,
            type: "string",
            description: "open (default): not answered yet; answered; or all."
          },
          user_id: {
            type: "integer",
            description: "Only the questions waiting on this person, asked of them or of a team they are on " \
                         "(ids from board_list_members)."
          },
          team_id: {
            type: "integer",
            description: "Only the questions asked of this team (ids from board_list_members)."
          },
          task_number: {
            type: "integer",
            description: "Only the questions on this task: its #N on the board."
          },
          limit: {
            type: "integer",
            description: "At most this many (default #{TaskComments::MentionList::LIMIT}, " \
                         "cap #{TaskComments::MentionList::MAX_LIMIT})."
          }
        }
      })
    end

    def execute
      require_workflow_context!
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      task = nil
      if params[:task_number].present?
        task = find_task(project.board_tasks)
        return error(task_not_found) unless task
      end

      rows = TaskComments::MentionList.new(project, state: params[:state], user_id: params[:user_id].presence,
                                                    team_id: params[:team_id].presence, task: task,
                                                    limit: params[:limit]).rows
      success({ mentions: rows }.to_json)
    end
  end
end
