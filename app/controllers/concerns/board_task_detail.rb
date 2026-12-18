# frozen_string_literal: true

# One task's detail — the board's drawer (`?n=`) and the task's own page render the
# same component, so both ship the same props under the same names: the component
# partially reloads them by name.
module BoardTaskDetail
  extend ActiveSupport::Concern

  # Epics offered as a parent in the create-task drawer. Nesting is one level deep and
  # projects run to a handful of epics, so the whole list ships; the cap only exists so a
  # pathological project cannot unbound the payload.
  EPIC_OPTIONS_LIMIT = 200

  private

  # Archived tasks are found too: a link to a task outlives its place on the board. Nothing
  # is preloaded: for one record a preload costs the query a lazy read does, the counts are
  # COUNTs instead of every comment and asset row, and a partial reload of another prop
  # reads none of it (Bullet, tasks_render_test).
  def find_project_task(number)
    current_project.board_tasks.find_by(number: number)
  end

  # What the task's pickers choose from: its column, fields, parent epic, tags and assignee.
  def board_options_props(board = nil)
    {
      columns: -> {
        columns = board ? board.ordered_columns : current_project.board_columns.in_project_order
        columns.with_tasks_count.preload(:boards, column_workflow_binding: :workflow)
               .map { |c| BoardColumnResource.new(c).to_h }
      },
      board_fields: -> { current_project.board_fields.map { |field| BoardFieldResource.new(field).to_h } },
      board_tags: -> { current_project.board_tasks.active.distinct.pluck(Arel.sql("unnest(tags)")).compact.sort },
      epics: -> {
        current_project.board_tasks.active.where(task_type: "epic").order(:title).limit(EPIC_OPTIONS_LIMIT)
                       .pluck(:id, :number, :title).map { |id, number, title| { id: id, number: number, title: title } }
      },
      members: -> { current_project.joined_member_users.map { |u| BoardMemberResource.new(u).to_h } },
      # docs/design/project-teams.md: a task can be assigned to a team instead of a person.
      teams: -> {
        current_project.project_teams.includes(:memberships)
                       .map { |team| { id: team.id, name: team.name, member_ids: team.memberships.map(&:user_id) } }
      }
    }
  end

  def task_detail_props(task)
    {
      task_cable_stream: -> { task ? inertia_cable_stream(task) : nil },
      selected_task: -> { task ? TaskDetailResource.new(task).to_h : nil },
      task_comments: -> {
        next [] unless task
        task.task_comments.with_details.order(created_at: :desc)
            .map { |c| TaskCommentResource.new(c).to_h }
      },
      task_assets: -> {
        next [] unless task
        task.task_assets.includes(:tracker_attachment).order(created_at: :desc).map { |a| TaskAssetResource.new(a).to_h }
      },
      task_activities: -> {
        next [] unless task
        field_labels = BoardField.labels_for(task.project_id)
        task.board_activities.includes(:actor, :board_task).order(created_at: :desc)
            .map { |a| BoardActivityResource.new(a, params: { without_changes: true, field_labels: field_labels }).to_h }
      },
      task_workflow_runs: -> {
        next [] unless task
        # The resource renders a row per step run, timed by its session; without the
        # preload a task with a run history costs queries per step run.
        task.workflow_runs.with_total_cost_cents.includes(:workflow, :runner, :user, :team, step_runs: %i[step terminal_session])
            .order(created_at: :desc)
            .map { |r| TaskWorkflowRunResource.new(r).to_h }
      },
      task_statistics: -> {
        next nil unless task
        TaskStatisticsResource.new(TaskStatisticsService.new(task: task).call).to_h
      },
      task_budget_defaults: -> { current_project.task_budget_defaults.map { |row| TaskBudgetDefaultResource.new(row).to_h } }
    }
  end
end
