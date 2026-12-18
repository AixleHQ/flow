# frozen_string_literal: true

module InternalTools
  class BoardUpdateTask < Base
    include Tools::TaskAssignment

    tool do
      display_name "Board Update Task"
      description "Update a task's title, description, priority, tags, task type, assignee, or the values of the " \
                  "board's own fields (see board_get_board_info)."
      tags :board
      input_schema({
        type: "object",
        required: [],
        properties: {
          tags: {
            type: "array",
            items: {
              type: "string"
            },
            description: "Replacement tag list"
          },
          title: {
            type: "string",
            description: "Updated task title"
          },
          task_id: {
            type: "integer",
            description: TASK_ID_PARAM
          },
          task_number: {
            type: "integer",
            description: TASK_NUMBER_PARAM
          },
          priority: {
            type: "string",
            description: "Updated task priority"
          },
          unassign: {
            type: "boolean",
            description: "Clear the current assignee, person or team. Cannot be combined with assignee_id or assignee_team_id."
          },
          task_type: {
            type: "string",
            description: "Updated task type"
          },
          assignee_id: {
            type: "integer",
            description: "User ID to assign the task to — must be a project member (see board_list_members)"
          },
          assignee_team_id: {
            type: "integer",
            description: "Team ID to assign the task to (see board_list_members): each run of the task goes to the " \
                         "member the team's strategy picks. Replaces a person assignee."
          },
          description: {
            type: "string",
            description: "Updated task description"
          },
          fields: {
            type: "object",
            description: BoardFields::Docs::WRITE_PARAM
          }
        }
      })
    end

    UPDATABLE_FIELDS = %w[title description priority tags task_type].freeze

    def execute
      require_workflow_context!
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      task = find_task(project.board_tasks)
      return error(task_not_found) unless task

      updates = params.slice(*UPDATABLE_FIELDS).reject { |_, v| v.nil? }
      return error(ASSIGNMENT_CONFLICT) if assignment_conflict?

      updates.merge!(assignment_updates)
      fields = params[:fields]
      return error("No valid fields to update") if updates.empty? && fields.nil?

      TaskService.update(task: task, params: fields.nil? ? updates : updates.merge("fields" => fields),
                         actor: session_user, actor_type: :agent, agent_name: agent_label)
      return error(task.errors.full_messages.to_sentence) if task.errors.any?

      success({
        id: task.id,
        number: task.number,
        title: task.title,
        assignee_id: task.assignee_id,
        assignee_team_id: task.assignee_team_id,
        fields: task.field_values,
        updated_fields: updates.keys + (fields.nil? ? [] : [ "fields" ])
      }.to_json)
    rescue ActiveRecord::RecordInvalid => e
      # An assignee who can't reach the project is the realistic case here, and
      # the step should read the reason rather than die on the exception.
      error(e.record.errors.full_messages.to_sentence.presence || e.message)
    end
  end
end
