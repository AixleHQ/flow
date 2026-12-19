# frozen_string_literal: true

class Web::Company::Projects::BoardsController < Web::Company::Projects::ApplicationController
  include BoardTaskDetail

  def show
    board = params[:board_key] ? keyed_board : last_opened_board
    return if performed?

    if board && (legacy_task = legacy_linked_task)
      redirect_to board_page_path(board, n: legacy_task.number)
    elsif board
      BoardVisit.record!(current_user, board)
      render_board_page(board)
    else
      render_empty_board_page
    end
  end

  private

  def last_opened_board
    BoardVisit.latest_board(current_user, current_project.boards) || current_project.boards.first
  end

  def keyed_board
    key = params[:board_key].to_s.upcase
    board = current_project.boards.find_by(key: key)
    return board if board

    fallback = last_opened_board
    if fallback
      redirect_to board_page_path(fallback), flash: { info: missing_board_notice(key, fallback) }
    else
      redirect_to company_project_board_path(current_project)
    end
  end

  # A task whose column this board does not hold opens on the board the person
  # opened last that holds it, else the column's first board, else its own page.
  def redirect_to_task_home(task)
    boards = task.board_column.boards
    home = BoardVisit.latest_board(current_user, boards) || boards.first
    if home
      redirect_to board_page_path(home, n: task.number)
    else
      redirect_to company_project_task_path(current_project, task.number)
    end
  end

  # A one-board project keeps /board in the links it makes.
  def board_page_path(board, **query)
    if current_project.boards.one?
      company_project_board_path(current_project, **query)
    else
      company_project_board_by_key_path(current_project, board.key, **query)
    end
  end

  def missing_board_notice(key, fallback)
    deleted = current_project.board_activities.where(event_type: "board_deleted")
                             .where("metadata ->> 'key' = ?", key).order(created_at: :desc).first
    if deleted
      "#{deleted.actor_display_name} deleted #{deleted.metadata['name']}. Its columns and tasks are still in the project."
    else
      "There is no board #{key} in this project. Opened #{fallback.name}."
    end
  end

  def switcher_boards
    counts = current_project.board_tasks.active.joins(board_column: :board_column_placements)
                            .group("board_column_placements.board_id").count
    current_project.boards.in_order.map do |board|
      { key: board.key, name: board.name, tasks_count: counts.fetch(board.id, 0) }
    end
  end

  # Every column of the project with its boards: the Add column combobox
  # offers them, and removing one from the board names where it still is.
  def project_columns
    current_project.board_columns.in_project_order.with_tasks_count.preload(:boards).map do |column|
      { id: column.id, name: column.name, tasks_count: column[:tasks_count].to_i,
        boards: column.boards.map { |board| { key: board.key, name: board.name } } }
    end
  end

  # Which runs are waiting on a slot is one query for the whole page; asking it
  # per card would put a join behind every ticket on the board.
  def serialize_board_tasks(tasks)
    tasks = tasks.to_a
    recent = WorkflowRun.recent_by_task(tasks.map(&:id), limit: BoardTaskResource::RECENT_RUNS)
    waiting = WorkflowRun.waiting_for_slot_ids(recent.values.flatten.map(&:id))
    run_waits = SessionAdmissionForecast.waits_by_run(current_project.company_id, waiting.to_a)
    column_names = BoardTaskResource.route_column_names(tasks)
    tasks.map do |task|
      BoardTaskResource.new(task, params: { waiting_runs: waiting, run_waits: run_waits, recent_runs: recent,
                                            column_names: column_names, without_description: true }).to_h
    end
  end

  def render_board_page(board)
    task = params[:n].present? ? find_project_task(params[:n]) : nil
    # A partial reload refreshes the page it is on: the drawer of a task just moved off this
    # board stays open, where a redirect would merge another board's props into this one.
    return redirect_to_task_home(task) if task && !board.holds?(task.board_column) && !request.inertia_partial?

    render inertia: "Projects/Board/BoardPage", props: {
      board: -> { BoardResource.new(board).to_h },
      boards: -> { switcher_boards },
      project_columns: -> { project_columns },
      **board_options_props(board),
      # Only the first page of each column. The column pulls its later pages from
      # Api::V1::Projects::Board::TasksController as it is scrolled, so this payload
      # stays the same size whether the board holds fifty tasks or five thousand.
      tasks: -> {
        current_project.board_tasks
                       .where(board_column_id: board.board_column_placements.select(:board_column_id))
                       .active
                       .first_per_column(BoardTask::PAGE_SIZE)
                       .with_card_counts
                       .includes(:assignee, :assignee_team, :gates, :task_budgets)
                       .in_board_order.then { |tasks| serialize_board_tasks(tasks) }
      },
      tasks_page_size: BoardTask::PAGE_SIZE,
      workflows: -> { current_project.workflows.not_drafts.order(:name).map { |w| BoardWorkflowResource.new(w).to_h } },
      view_presets: -> {
        current_project.board_view_presets.visible_to(current_user).order(:name)
                       .map { |p| BoardViewPresetResource.new(p).to_h }
      },
      current_user_id: -> { current_user.id },
      cable_stream: -> { inertia_cable_stream(board) },
      recent_activities: InertiaRails.defer {
        field_labels = BoardField.labels_for(current_project.id)
        BoardActivity.for_board(board).includes(:actor, :board_task)
                     .order(created_at: :desc).limit(20)
                     .map { |a| BoardActivityResource.new(a, params: { without_changes: true, field_labels: field_labels }).to_h }
      },
      **task_detail_props(task)
    }
  end

  def render_empty_board_page
    render inertia: "Projects/Board/BoardPage", props: {
      board: nil,
      boards: [],
      project_columns: [],
      board_presets: -> { BoardPresets.all.map { |p| BoardPresetResource.new(p).to_h } },
      columns: [],
      tasks: [],
      tasks_page_size: BoardTask::PAGE_SIZE,
      board_fields: [],
      board_tags: [],
      epics: [],
      members: [],
      teams: [],
      workflows: [],
      view_presets: [],
      current_user_id: -> { current_user.id },
      recent_activities: [],
      selected_task: nil,
      task_comments: [],
      task_assets: [],
      task_activities: [],
      task_workflow_runs: [],
      task_statistics: nil,
      task_budget_defaults: []
    }
  end

  # `?task=` carried the global task id before tasks were numbered, and links
  # with it are still around, so it keeps meaning the id.
  def legacy_linked_task
    return if params[:task].blank? || params[:n].present?

    current_project.board_tasks.find_by(id: params[:task])
  end
end
