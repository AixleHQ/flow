# frozen_string_literal: true

class Web::Company::Projects::TasksController < Web::Company::Projects::ApplicationController
  include BoardTaskDetail
  include NotFoundPage

  def show
    task = find_project_task(params[:number])
    return render_not_found unless task

    read_notifications_about(task, *TaskCommentMention.of_task(task).waiting_on(current_user.id))
    render inertia: "Projects/Board/TaskPage", props: {
      **board_options_props,
      **task_detail_props(task),
      current_user_id: -> { current_user.id }
    }
  end
end
