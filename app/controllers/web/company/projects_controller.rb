# frozen_string_literal: true

class Web::Company::ProjectsController < Web::Company::ApplicationController
  def index
    # Current-company slice only: a dual-membership user must not see their
    # other companies' projects here (for_user alone spans all memberships).
    projects = Project.for_user(current_user)
                      .for_company(current_company)
                      .includes(:owner, :collaborators)
                      .select(
                        "projects.*",
                        "(SELECT COUNT(*) FROM project_collaborators WHERE project_collaborators.project_id = projects.id) AS cached_collaborators_count",
                        "(SELECT MAX(terminal_sessions.started_at) FROM terminal_sessions WHERE terminal_sessions.project_id = projects.id) AS cached_last_activity_at",
                        "(SELECT COUNT(*) FROM terminal_sessions WHERE terminal_sessions.project_id = projects.id) AS cached_sessions_count",
                        "(SELECT COUNT(*) FROM workflows WHERE workflows.scope_type = 'Project' AND workflows.scope_id = projects.id AND workflows.deleted_at IS NULL AND workflows.draft_of_id IS NULL) AS cached_workflows_count",
                        "(SELECT COUNT(*) FROM board_tasks INNER JOIN boards ON boards.id = board_tasks.board_id WHERE boards.project_id = projects.id) AS cached_board_tasks_count"
                      )
                      .favorites_first_for(current_user)
                      .order(:name)

    # One query for the whole list instead of a per-project lookup in the
    # resource. The page re-sorts client-side (name / last activity / newest),
    # keeping favorites first in every mode — the SQL order above is what an
    # unsorted render and the sidebar's list agree on.
    favorite_project_ids = current_user.project_favorites.pluck(:project_id).to_set

    render inertia: "Projects/IndexPage", props: {
      projects: projects.map { |p|
        ProjectResource.new(p, params: { with_members: true, favorite_project_ids: favorite_project_ids }).to_h
      },
      waiting: (waiting_summary if Deployment.saas?)
    }
  end

  def show
    redirect_to company_project_overview_index_path(params[:id])
  end

  def create
    project = current_company.projects.new(project_params.merge(owner: current_user))

    if project.save
      redirect_to company_project_overview_index_path(project)
    else
      redirect_back fallback_location: company_projects_path, inertia: { errors: project.errors }
    end
  end

  def destroy
    project = Project.for_user_in_company(current_user, current_company).find(params[:id])
    project.destroy!
    redirect_to company_projects_path, notice: "Project deleted"
  end

  private

  # Nil while nothing waits: the page is then exactly as it was
  # (docs/design/worker-priorities.md §7.2).
  # One query: separate count and minimum reads raced a draining queue, and the
  # minimum came back nil after the count had found waiters.
  def waiting_summary
    rows = SessionAdmission.queued.of_company(current_company.id)
                           .group("terminal_sessions.project_id")
                           .pluck(Arel.sql("terminal_sessions.project_id"), Arel.sql("COUNT(*)"),
                                  Arel.sql("MIN(session_admissions.created_at)"))
    return nil if rows.empty?

    {
      count: rows.sum { |_, count, _| count },
      oldest_since: rows.map(&:last).min.iso8601,
      projects: rows.map { |project_id, count, _| { project_id: project_id, count: count } },
      add_workers: add_workers_prompt.for_company(SessionAdmissionForecast.new(current_company.id))
    }
  end

  def project_params
    params.require(:project).permit(:name, :description, :visibility)
  end
end
