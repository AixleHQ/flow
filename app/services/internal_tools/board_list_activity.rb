# frozen_string_literal: true

module InternalTools
  class BoardListActivity < Base
    tool do
      display_name "Board List Activity"
      description "List the project's activity feed, the record of every column move, comment, archiving, " \
                  "attached file, Wait and workflow start or end, with who did it (human, agent or system). " \
                  "Each row has the event type, the task (number and title), the actor, the time and " \
                  "`details`: for task_moved the from_column and to_column, for a workflow event the " \
                  "workflow_name and workflow_run_id. Filter by event types, one task, a time window " \
                  "and, for task_moved, the column the task moved to: event_types [\"task_moved\"] with " \
                  "to_column \"Done\" and a from/until window lists the tasks that entered Done in that " \
                  "period, and a task (task_number or task_id) alone with order \"oldest\" lists one task's " \
                  "whole life. " \
                  "Newest first by default, paged with limit and offset; has_more says whether another " \
                  "page follows. Scoped to this session's own project."
      tags :board_supervision
      read_only
      param :event_types, type: :array, items: { "type" => "string", "enum" => BoardActivity.event_type.values.map(&:to_s) },
                          description: "Only these event types (default: all)."
      param :board, type: :string, description: BOARD_PARAM
      param :task_number, type: :integer, description: Tools::TaskLookup::TASK_NUMBER_PARAM
      param :task_id, type: :integer, description: Tools::TaskLookup::TASK_ID_PARAM
      param :from, type: :string, description: "Only events at or after this time (ISO 8601, e.g. 2026-11-23T00:00:00Z; a bare date means 00:00 UTC)."
      param :until, type: :string, description: "Only events before this time (ISO 8601)."
      param :to_column, type: :string,
                        description: "Only task_moved events into the column with this name (exact name, case-insensitive). It keeps only task_moved events, so together with event_types that leave out task_moved it returns no rows."
      param :actor_type, type: :string, enum: %w[human agent system], description: "Only events by this kind of actor."
      param :order, type: :string, enum: %w[newest oldest], description: "Sort order (default newest)."
      param :limit, type: :integer, description: "Rows per page (default 50, cap 200)."
      param :offset, type: :integer, description: "Rows to skip (default 0)."
    end

    DEFAULT_LIMIT = 50
    MAX_LIMIT = 200
    ORDERS = %w[newest oldest].freeze

    def execute
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      board = named_board(project)
      scope = board ? BoardActivity.for_board(board) : BoardActivity.for_project(project)
      scope, refusal = apply_filters(scope, project)
      return error(refusal) if refusal

      limit = requested_limit
      offset = [ params[:offset].to_i, 0 ].max
      rows = ordered(scope).includes(:actor, :board_task).offset(offset).limit(limit + 1).to_a
      has_more = rows.size > limit
      rows = rows.first(limit)

      field_labels = BoardField.labels_for(project.id)
      success({ project_id: project.id, count: rows.size, offset: offset, limit: limit, has_more: has_more,
                next_offset: has_more ? offset + limit : nil, order: order,
                activities: rows.map { |row| row_for(row, field_labels) } }.to_json)
    end

    private

    def order = params[:order].presence || "newest"

    def requested_limit
      requested = params[:limit].present? ? params[:limit].to_i : DEFAULT_LIMIT
      requested.clamp(1, MAX_LIMIT)
    end

    def ordered(scope)
      order == "oldest" ? scope.order(created_at: :asc, id: :asc) : scope.order(created_at: :desc, id: :desc)
    end

    # Returns [scope, nil], or [nil, refusal] for a value that cannot be read.
    def apply_filters(scope, project)
      return [ nil, "order must be one of: #{ORDERS.join(', ')}" ] unless ORDERS.include?(order)

      types = Array(params[:event_types]).map(&:to_s).compact_blank
      unknown = types - BoardActivity.event_type.values.map(&:to_s)
      return [ nil, "Unknown event types: #{unknown.join(', ')}" ] if unknown.any?

      scope = scope.where(event_type: types) if types.any?

      if params[:actor_type].present?
        return [ nil, "actor_type must be one of: human, agent, system" ] unless BoardActivity.actor_type.values.map(&:to_s).include?(params[:actor_type].to_s)

        scope = scope.where(actor_type: params[:actor_type])
      end

      if params[:task_number].present? || params[:task_id].present?
        task = find_task(project.board_tasks)
        return [ nil, task_not_found ] unless task

        scope = scope.where(board_task_id: task.id)
      end

      if params[:to_column].present?
        scope = scope.where(event_type: "task_moved")
                     .where("LOWER(BTRIM(board_activities.metadata->>'to_column')) = LOWER(BTRIM(?))", params[:to_column].to_s)
      end

      from, from_refusal = parse_time(:from)
      return [ nil, from_refusal ] if from_refusal

      untill, until_refusal = parse_time(:until)
      return [ nil, until_refusal ] if until_refusal

      scope = scope.where(created_at: from..) if from
      scope = scope.where(created_at: ...untill) if untill
      [ scope, nil ]
    end

    def parse_time(key)
      return [ nil, nil ] if params[key].blank?

      value = params[key].to_s
      [ value.match?(/\A\d{4}-\d{2}-\d{2}\z/) ? Date.iso8601(value).in_time_zone("UTC") : Time.iso8601(value), nil ]
    rescue ArgumentError
      [ nil, "#{key} must be an ISO 8601 time, e.g. 2026-11-23T00:00:00Z" ]
    end

    def row_for(activity, field_labels)
      task = activity.board_task
      metadata = activity.metadata || {}
      {
        id: activity.id,
        event_type: activity.event_type,
        task_number: task&.number,
        task_title: task&.title || metadata["title"],
        actor_type: activity.actor_type,
        actor: activity.actor_display_name,
        at: activity.created_at,
        details: metadata.except("changes"),
        changed_fields: activity.event_type.to_s == "task_updated" ? BoardActivityChanges.new(activity, field_labels: field_labels).labels : nil
      }.compact
    end
  end
end
