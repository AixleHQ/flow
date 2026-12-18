# frozen_string_literal: true

module InternalTools
  class BoardListTasks < Base
    tool do
      display_name "Board List Tasks"
      description "List tasks of the current project one page at a time, with optional filters for " \
                  "search text, parent epic, column, tag, task type, assignee or field values. Each row carries the task's " \
                  "`number`, the #N people see on the board. Rows carry no description — read a task's " \
                  "description with board_get_task. Archived tasks are left out, as on the board, " \
                  "unless include_archived is true."
      tags :board
      input_schema({
        type: "object",
        required: [],
        properties: {
          board: {
            type: "string",
            description: BOARD_PARAM
          },
          query: {
            type: "string",
            description: "Words from the task title, or a task number (`12` or `#12`) — the board's search box"
          },
          parent_task_id: {
            type: "integer",
            description: "Filter to subtasks of this epic's internal task ID, not its #N board number"
          },
          tag: {
            type: "string",
            description: "Filter tasks by tag"
          },
          task_type: {
            type: "string",
            description: "Filter tasks by task type"
          },
          assignee_id: {
            type: "integer",
            description: "Filter tasks by assignee user ID"
          },
          column_name: {
            type: "string",
            description: "Filter tasks to a column by name"
          },
          include_archived: {
            type: "boolean",
            description: "Also list archived tasks (default false). Each row's `archived` tells them apart"
          },
          fields: {
            type: "object",
            description: BoardFields::Docs::FILTER_PARAM
          },
          limit: {
            type: "integer",
            description: "Tasks per page (default 25, max 100)"
          },
          offset: {
            type: "integer",
            description: "Tasks to skip before the page starts (default 0). The response carries " \
                         "`total` and `has_more`; prefer a filter over walking a large board"
          }
        }
      })
    end

    # A row still carries gates, recent runs and counts, so a page is far from free
    # even with descriptions gone. 25 is what the board page itself loads per column.
    DEFAULT_LIMIT = 25
    MAX_LIMIT = 100

    # The three counts a card shows, as scalar subqueries in the page's own query —
    # the alternative is three extra queries per task.
    COUNTS_SQL = <<~SQL.squish
      board_tasks.*,
      (SELECT COUNT(*) FROM task_comments WHERE board_task_id = board_tasks.id) AS comments_count,
      (SELECT COUNT(*) FROM board_tasks children WHERE children.parent_task_id = board_tasks.id) AS children_count,
      (SELECT COUNT(*) FROM task_assets WHERE board_task_id = board_tasks.id) AS assets_count
    SQL

    def execute
      require_workflow_context!
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      scope = filtered(project.board_tasks)
      board = named_board(project)
      scope = scope.where(board_column_id: board.board_column_placements.select(:board_column_id)) if board
      scope = BoardFields::Filter.apply(scope, project: project, conditions: params[:fields])
      total = scope.count
      limit = requested_limit
      offset = requested_offset
      page_tasks = page(scope, limit, offset).to_a
      @waiting_runs = WorkflowRun.waiting_for_slot_ids(page_tasks.flat_map { |t| t.workflow_runs.map(&:id) })
      @column_names = BoardTaskResource.route_column_names(page_tasks)
      rows = page_tasks.map { |task| row(task) }

      success({ tasks: rows, total: total, limit: limit, offset: offset,
                has_more: offset + rows.size < total }.to_json)
    rescue BoardFields::Filter::Invalid => e
      error(e.message)
    end

    private

    def filtered(scope)
      scope = scope.active unless ActiveModel::Type::Boolean.new.cast(params[:include_archived])
      scope = scope.matching(params[:query]) if params[:query].present?
      scope = scope.where(parent_task_id: params[:parent_task_id]) if params[:parent_task_id].present?
      scope = scope.joins(:board_column).merge(BoardColumn.named(params[:column_name])) if params[:column_name].present?
      scope = scope.with_tag(params[:tag]) if params[:tag].present?
      scope = scope.where(task_type: params[:task_type]) if params[:task_type].present?
      scope = scope.where(assignee_id: params[:assignee_id]) if params[:assignee_id].present?
      scope
    end

    # `preload` rather than `includes`: the flat ordering already joins
    # board_columns, and a second strategy on the same query would fight the
    # custom SELECT above. board_column itself is not preloaded — a row reports
    # `board_column_id`, never the column record.
    def page(scope, limit, offset)
      scope.select(Arel.sql(COUNTS_SQL))
           .preload(:assignee, :workflow_runs, :gates, :task_budgets)
           .in_flat_order
           .limit(limit)
           .offset(offset)
    end

    # Descriptions are the one unbounded field on a task, and listing a whole
    # board's worth of them is what used to make this tool cost thousands of
    # tokens. Dropped after serialization rather than left out of the SELECT
    # because the resource reads the attribute.
    def row(task)
      BoardTaskResource.new(task, params: { snake_keys: true, waiting_runs: waiting_runs, column_names: @column_names })
                       .to_h.except("description")
    end

    def waiting_runs
      @waiting_runs || Set.new
    end

    def requested_limit
      params[:limit].present? ? params[:limit].to_i.clamp(1, MAX_LIMIT) : DEFAULT_LIMIT
    end

    def requested_offset
      [ params[:offset].to_i, 0 ].max
    end
  end
end
