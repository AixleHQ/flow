# frozen_string_literal: true

class Web::Company::Projects::TasksController < Web::Company::Projects::ApplicationController
  include BoardTaskDetail
  include NotFoundPage

  # One list of the project's tasks across its boards. Rows load from the tasks
  # API, page by page; a row opens its task in a drawer over the list (`?n=`).
  def index
    task = params[:n].present? ? find_project_task(params[:n]) : nil
    render inertia: "Projects/Tasks/TasksListPage", props: {
      boards: -> { current_project.boards.in_order.map { |b| { id: b.id, key: b.key, name: b.name } } },
      project_columns: -> {
        current_project.board_columns.in_project_order.preload(:boards).map do |column|
          { id: column.id, name: column.name, boards: column.boards.map { |b| { id: b.id, key: b.key, name: b.name } } }
        end
      },
      view_presets: -> {
        current_project.board_view_presets.visible_to(current_user).order(:name)
                       .map { |p| BoardViewPresetResource.new(p).to_h }
      },
      tasks_page_size: BoardTask::PAGE_SIZE,
      cable_stream: -> { inertia_cable_stream(current_project, :tasks) },
      **board_options_props(current: task&.board_column&.boards&.first),
      **task_detail_props(task),
      current_user_id: -> { current_user.id }
    }
  end

  def show
    task = find_project_task(params[:number])
    return render_not_found unless task

    read_notifications_about(task, *TaskCommentMention.of_task(task).waiting_on(current_user.id))
    render inertia: "Projects/Board/TaskPage", props: {
      boards: -> { current_project.boards.in_order.map { |b| { key: b.key, name: b.name } } },
      **board_options_props(current: task.board_column.boards.first),
      **task_detail_props(task),
      current_user_id: -> { current_user.id }
    }
  end
end
