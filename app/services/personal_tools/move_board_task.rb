# frozen_string_literal: true

module PersonalTools
  class MoveBoardTask < Base
    tool do
      display_name "Move Board Task"
      description "Move a task to another column of the project (optionally to a specific position). With a " \
                  "board, the column must be on that board."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :board, type: :string, description: BOARD_PARAM
      param :task_number, type: :integer, description: TASK_NUMBER_PARAM
      param :task_id, type: :integer, description: TASK_ID_PARAM
      param :column_id, type: :integer, description: "Destination column id.", required: true
      param :position, type: :integer, description: "Optional 0-based position within the column."
    end

    def execute
      project = find_project!
      authorize!(project, :move?, policy: Web::Company::Projects::Board::TasksPolicy, project: project)
      resolver = board_resolver(project)
      board = resolver.find(params[:board])
      task = find_task(project.board_tasks)
      return error(task_not_found) unless task

      column = resolver.check_column!(board, resolver.column_by_id(params[:column_id]))
      return error("Column #{params[:column_id]} not found in this project") unless column

      from = task.board_column&.name
      TaskService.move(task: task, to_column: column, position: params[:position], actor: user, actor_type: :human)
      success(id: task.id, number: task.number, title: task.title, from_column: from, to_column: column.name,
              boards: column.boards.map(&:key))
    rescue Boards::Error => e
      error(e.message)
    end
  end
end
