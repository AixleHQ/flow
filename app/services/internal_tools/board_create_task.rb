# frozen_string_literal: true

module InternalTools
  class BoardCreateTask < Base
    tool do
      display_name "Board Create Task"
      description "Create a new board task in the current board, optionally targeting a specific column."
      tags :board
      input_schema({
        type: "object",
        required: %w[title],
        properties: {
          tags: {
            type: "array",
            items: {
              type: "string"
            },
            description: "Optional task tags"
          },
          title: {
            type: "string",
            description: "Task title"
          },
          task_type: {
            type: "string",
            description: "Task type"
          },
          column_name: {
            type: "string",
            description: "Target column name. Defaults to the first column."
          },
          assignee_id: {
            type: "integer",
            description: "Optional user ID to assign the task to — must be a project member (see board_list_members)"
          },
          assignee_team_id: {
            type: "integer",
            description: "Optional team ID to assign the task to instead (see board_list_members): each run of the " \
                         "task goes to the member the team's strategy picks."
          },
          description: {
            type: "string",
            description: "Task description"
          },
          fields: {
            type: "object",
            description: BoardFields::Docs::WRITE_PARAM
          }
        }
      })
    end

    def execute
      require_workflow_context!
      board = BoardContextResolver.resolve(session)
      return error("No board available in current context") unless board

      column = if params[:column_name].present?
                 board.board_columns.find_by(name: params[:column_name])
      else
                 board.board_columns.order(:position).first
      end
      return error("Column '#{params[:column_name]}' not found") unless column

      task = board.board_tasks.build(
        board_column: column,
        title: params[:title],
        description: params[:description],
        task_type: params[:task_type] || :not_specified,
        assignee_id: params[:assignee_id].presence,
        assignee_team_id: params[:assignee_team_id].presence,
        tags: params[:tags] || []
      )
      task.assign_fields(params[:fields]) unless params[:fields].nil?
      task.save!
      TaskService.announce_assignment(task, before: [ nil, nil ], actor: nil, agent_name: agent_label)

      success({
        id: task.id,
        number: task.number,
        title: task.title,
        column: column.name,
        assignee_id: task.assignee_id,
        assignee_team_id: task.assignee_team_id,
        position: task.position,
        fields: task.field_values
      }.to_json)
    rescue ActiveRecord::RecordInvalid => e
      # An assignee who can't reach the project is the realistic case here, and
      # the step should read the reason rather than die on the exception.
      error(e.record.errors.full_messages.to_sentence.presence || e.message)
    end
  end
end
