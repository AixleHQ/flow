# frozen_string_literal: true

module InternalTools
  class BoardArchiveTask < Base
    tool do
      display_name "Board Archive Task"
      description "Archive a task: it leaves the board but keeps its comments, files and history, and " \
                  "board_list_tasks lists it again with include_archived. Pass archived=false to unarchive it."
      tags :board
      input_schema({
        type: "object",
        required: [],
        properties: {
          task_id: {
            type: "integer",
            description: TASK_ID_PARAM
          },
          task_number: {
            type: "integer",
            description: TASK_NUMBER_PARAM
          },
          archived: {
            type: "boolean",
            description: "true archives (the default); false unarchives."
          }
        }
      })
    end

    def execute
      require_workflow_context!
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      task = find_task(project.board_tasks)
      return error(task_not_found) unless task

      actor = session_user
      return error("Cannot determine the acting user") unless actor

      if archive?
        TaskService.archive(task: task, actor: actor, actor_type: :agent)
      else
        TaskService.unarchive(task: task, actor: actor, actor_type: :agent)
      end
      return error("Failed to update task: #{task.errors.full_messages.to_sentence}") if task.errors.any?

      success({
        id: task.id,
        number: task.number,
        title: task.title,
        archived: task.archived?,
        archived_at: task.archived_at
      }.to_json)
    end

    private

    def archive?
      params[:archived].nil? || ActiveModel::Type::Boolean.new.cast(params[:archived]) != false
    end
  end
end
