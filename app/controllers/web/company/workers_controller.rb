# frozen_string_literal: true

# Company → Workers (docs/design/worker-priorities.md §7.1): what waits for a
# worker and in what order, what each busy worker is doing, and how the
# projects get workers. Where we host only. Every member sees it; a session of
# a project the viewer cannot open shows as another project's, with nothing
# about it.
#
# Deliberately no utilisation: no "2 of 4", no idle workers, no history (§7.5).
class Web::Company::WorkersController < Web::Company::ApplicationController
  before_action :require_saas

  def show
    forecast = SessionAdmissionForecast.new(current_company.id)
    allocation = SessionConcurrencyAllocation.new(company_id: current_company.id)
    running = forecast.running.to_a
    preload_details(forecast.waiting.map(&:admission) + running)

    render inertia: "Company/Workers/WorkersPage", props: {
      waiting: forecast.waiting.map do |entry|
        session_row(entry.admission).merge(position: entry.position, cause: entry.cause, project_max: entry.project_cap,
                                           since: entry.admission.created_at.iso8601)
      end,
      running: running.map { |admission| session_row(admission).merge(since: admission.admitted_at.iso8601) },
      workers: forecast.workers,
      projects: project_rows,
      guaranteed: allocation.reserved_by_all,
      guarantees_paused: allocation.paused?,
      can_manage: settings_policy.update?
    }
  end

  private

  def require_saas
    raise ActionController::RoutingError, "Not Found" unless Deployment.saas?
  end

  def settings_policy
    @settings_policy ||= Web::Company::SettingsPolicy.new(policy_context, current_company)
  end

  def accessible_project_ids
    @accessible_project_ids ||= Project.for_user(current_user).for_company(current_company).pluck(:id).to_set
  end

  # Only what is shown: a session of a project the viewer cannot open shows
  # nothing but that it exists.
  def preload_details(admissions)
    preload(admissions, :terminal_session)
    visible = admissions.map(&:terminal_session).select { |session| accessible_project_ids.include?(session.project_id) }
    preload(visible, [ :project, { step_run: [ :step, { workflow_run: %i[workflow board_task] } ] } ])
  end

  def preload(records, associations)
    ActiveRecord::Associations::Preloader.new(records: records, associations: associations).call
  end

  def session_row(admission)
    session = admission.terminal_session
    return { id: admission.id, project: nil } unless accessible_project_ids.include?(session.project_id)

    step_run = session.step_run
    run = step_run&.workflow_run
    task = run&.board_task
    {
      id: admission.id,
      project: { id: session.project_id, name: session.project.name },
      session_id: session.id,
      agent_type: session.agent_type,
      workflow_name: run&.workflow&.name,
      step_name: step_run&.step&.name,
      task: task && { number: task.number, title: task.title }
    }
  end

  def project_rows
    projects = Project.for_user(current_user).for_company(current_company).order(:name)
    limits = SessionConcurrencyLimit.for_projects.where(scope_id: projects.select(:id))
                                    .pluck(:scope_id, :guaranteed_sessions, :max_sessions)
                                    .to_h { |id, guaranteed, max| [ id, [ guaranteed, max ] ] }
    projects.map do |project|
      guaranteed, max = limits[project.id]
      { id: project.id, name: project.name, guaranteed_sessions: guaranteed, max_sessions: max }
    end
  end
end
