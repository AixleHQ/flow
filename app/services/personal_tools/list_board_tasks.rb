# frozen_string_literal: true

module PersonalTools
  class ListBoardTasks < Base
    tool do
      display_name "List Board Tasks"
      description "List a project's tasks one page at a time, optionally narrowed to one board and filtered by " \
                  "search text, column, tag or field values. Each row carries the task's `number`, the #N " \
                  "people see on the board, and the boards that show it. Rows carry no description — read one " \
                  "with get_board_task. Archived tasks are left out, as on the board, unless include_archived " \
                  "is true."
      audience :user
      tags :board
      read_only
      param :project_id, type: :integer, description: "Project id.", required: true
      param :board, type: :string, description: BOARD_PARAM
      param :query, type: :string,
            description: "Words from the task title, or a task number (`12` or `#12`) — the board's search box."
      param :column_id, type: :integer, description: "Filter to a column id."
      param :tag, type: :string, description: "Filter by tag."
      param :fields, type: :object, description: BoardFields::Docs::FILTER_PARAM
      param :include_archived, type: :boolean,
            description: "Also list archived tasks (default false). Each row's `archived` tells them apart."
      param :limit, type: :integer, description: "Rows per page (default 50, cap 100)."
      param :offset, type: :integer,
            description: "Rows to skip before the page starts (default 0). The response " \
                         "carries `total` and `has_more`."
    end

    DEFAULT_LIMIT = 50
    MAX_LIMIT = 100

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::Board::TasksPolicy, project: project)
      require_a_board!(project)
      board = board_resolver(project).find(params[:board])

      tasks = project.board_tasks.preload(:assignee, board_column: :boards)
      tasks = tasks.where(board_column_id: board.board_column_placements.select(:board_column_id)) if board
      tasks = tasks.matching(params[:query]) if params[:query].present?
      tasks = tasks.where(board_column_id: params[:column_id]) if params[:column_id].present?
      tasks = tasks.with_tag(params[:tag]) if params[:tag].present?
      tasks = tasks.active unless ActiveModel::Type::Boolean.new.cast(params[:include_archived])
      tasks = BoardFields::Filter.apply(tasks, project: project, conditions: params[:fields])

      total = tasks.count
      limit = requested_limit
      offset = requested_offset
      rows = tasks.in_flat_order(board).limit(limit).offset(offset).map do |t|
        { id: t.id, number: t.number, title: t.title, task_type: t.task_type, priority: t.priority,
          column: t.board_column&.name, column_id: t.board_column_id, boards: t.board_column.boards.map(&:key),
          assignee: t.assignee&.name, assignee_id: t.assignee_id, tags: t.tags, fields: t.field_values,
          archived: t.archived? }
      end
      success({ project_id: project.id, board: board&.key, total: total, limit: limit, offset: offset,
                has_more: offset + rows.size < total, tasks: rows }.compact)
    rescue Boards::Error, BoardFields::Filter::Invalid => e
      error(e.message)
    end

    private

    def requested_limit
      params[:limit].present? ? params[:limit].to_i.clamp(1, MAX_LIMIT) : DEFAULT_LIMIT
    end

    def requested_offset
      [ params[:offset].to_i, 0 ].max
    end
  end
end
