# frozen_string_literal: true

module PersonalTools
  class CreateBoardTask < Base
    tool do
      display_name "Create Board Task"
      description "Create a task in a project's column. Column ids come from list_board_columns; with " \
                  "`board`, the column must be on that board."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id.", required: true
      param :board, type: :string, description: BOARD_PARAM
      param :column_id, type: :integer, description: "Target column id (from list_board_columns).", required: true
      param :title, type: :string, description: "Task title.", required: true
      param :description, type: :string, description: "Task description (markdown)."
      param :task_type, type: :string, description: "Task type."
      param :priority, type: :string, description: "Task priority."
      param :assignee_id, type: :integer,
            description: "User id to assign the task to — must be a project member (see list_project_members)."
      param :assignee_team_id, type: :integer,
            description: "Team id to assign the task to (see list_project_teams): each run of the task goes to the " \
                         "member the team's strategy picks. Instead of assignee_id."
      param :tags, type: :array, description: "Task tags.", items: { type: "string" }
      param :fields, type: :object, description: BoardFields::Docs::WRITE_PARAM
    end

    def execute
      project = find_project!
      authorize!(project, :create?, policy: Web::Company::Projects::Board::TasksPolicy, project: project)
      require_a_board!(project)
      resolver = board_resolver(project)
      board = resolver.find(params[:board])
      column = target_column(resolver, board)
      return error("Column #{params[:column_id]} not found in this project") unless column

      task = TaskService.create(
        project: project,
        params: { board_column: column, title: params[:title], description: params[:description],
                  task_type: params[:task_type].presence || :not_specified,
                  priority: params[:priority].presence, assignee_id: params[:assignee_id].presence,
                  assignee_team_id: params[:assignee_team_id].presence,
                  tags: params[:tags] || [], fields: params[:fields] }.compact,
        actor: user
      )
      return error("Failed to create task: #{task.errors.full_messages.to_sentence}") unless task.persisted?

      success(id: task.id, number: task.number, title: task.title, column: column.name, column_id: column.id,
              boards: column.boards.map(&:key), assignee_id: task.assignee_id,
              assignee_team_id: task.assignee_team_id, position: task.position, fields: task.field_values)
    rescue Boards::Error => e
      error(e.message)
    end

    private

    def target_column(resolver, board)
      column = resolver.column_by_id(params[:column_id])
      column && resolver.check_column!(board, column)
    end
  end
end
