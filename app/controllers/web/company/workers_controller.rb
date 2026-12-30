# frozen_string_literal: true

# Company → Workers (docs/design/worker-priorities.md §7.1): what waits for a
# worker and in what order, what each busy worker is doing, and how the
# projects get workers. Where we host only. Every member sees it; a session of
# a project the viewer cannot open shows as another project's, with whose it is
# and nothing about its work.
#
# Deliberately no utilisation: no "2 of 4", no idle workers, no history (§7.5).
class Web::Company::WorkersController < Web::Company::ApplicationController
  before_action :require_saas

  def show
    forecast = SessionAdmissionForecast.new(current_company.id)
    allocation = SessionConcurrencyAllocation.new(company_id: current_company.id)
    running = forecast.running.to_a
    preload_details(forecast.waiting.map(&:admission) + running)
    first = first_in_project(forecast.waiting)
    read_notifications_about(current_company)

    render inertia: "Company/Workers/WorkersPage", props: {
      waiting: forecast.waiting.map do |entry|
        session_row(entry.admission).merge(position: entry.position, cause: entry.cause, project_max: entry.project_cap,
                                           since: entry.admission.created_at.iso8601,
                                           can_move: !first.include?(entry.admission.id) && can_move?(entry.admission))
      end,
      running: running.map { |admission| running_row(admission) },
      terminal_presence: InertiaRails.defer { terminal_presence(running) },
      workers: forecast.workers,
      default_max: SessionAdmissionPolicy.default_project_cap(current_company.id),
      project_workers: project_rows,
      guaranteed: allocation.reserved_by_all,
      guarantees_paused: allocation.paused?,
      add_workers: add_workers_prompt.for_company(forecast),
      overdue_minutes: SessionAdmissionPolicy.max_wait.in_minutes.to_i,
      can_manage: manages_workers?,
      trial_workers: (Billing::Trial::WORKERS if Billing::Trial.workers_fixed?(current_company))
    }
  end

  # Every changed project's priority, guarantee and maximum, saved together or
  # not at all. During the free trial the company runs one worker whatever is
  # set, so only the priorities change. Without a company limit only the
  # maximum does.
  def update
    rows = params.require(:projects).map { |row| row.permit(:id, :priority, :guaranteed, :max) }
    projects = current_company.projects.find(rows.pluck(:id)).index_by(&:id)
    changes = rows.map do |row|
      [ projects.fetch(row[:id].to_i),
        { priority: row[:priority].presence, guaranteed: row[:guaranteed].to_s.strip.presence,
          max: row[:max].to_s.strip.presence } ]
    end
    errors = ProjectWorkerSettings.update(changes, limits: !Billing::Trial.workers_fixed?(current_company),
                                                   guarantees: !Billing::EffectiveCapacity.for_company(current_company.id).nil?)

    if errors.any?
      redirect_to company_workers_path, inertia: { errors: errors }
    else
      redirect_to company_workers_path, notice: saved_notice(changes.map(&:first))
    end
  end

  # First in its own project's queue; other projects are not passed.
  def move_to_top
    admission = SessionAdmission.queued.of_company(current_company.id).find(params[:id])
    raise Pundit::NotAuthorizedError unless can_move?(admission)

    SessionAdmissionService.move_to_top!(admission)
    redirect_to company_workers_path, notice: "Moved to the top of #{admission.terminal_session.project.name}'s queue"
  end

  # Frees a worker held by an interactive session, a hidden project's included: the
  # session keeps its work for its owner, and the page names nobody's project.
  def suspend
    session = SessionAdmission.occupied.of_company(current_company.id).find(params[:id]).terminal_session
    raise Pundit::NotAuthorizedError unless Sessions::Suspension.allowed?(session, current_user)

    Sessions::Lifecycle.suspend(session, by: current_user)
    redirect_to company_workers_path, notice: "Suspending the session. Its worker is free once its files are saved."
  rescue TerminalSession::InvalidStateError => e
    redirect_to company_workers_path, alert: e.message
  end

  private

  def require_saas
    raise ActionController::RoutingError, "Not Found" unless Deployment.saas?
  end

  # The session each project starts next, sessions a person waits on aside:
  # moving it to the top would change nothing.
  def first_in_project(waiting)
    waiting.map(&:admission)
           .reject { |admission| admission.queue_class == SessionAdmissionKey::PERSON_WAITING }
           .uniq(&:session_admission_pool_id)
           .to_set(&:id)
  end

  # A session a person waits on is ahead of every move already.
  def can_move?(admission)
    Web::Company::WorkersPolicy.new(policy_context, :workers).move_to_top? &&
      admission.queue_class != SessionAdmissionKey::PERSON_WAITING &&
      accessible_project_ids.include?(admission.terminal_session.project_id)
  end

  def saved_notice(projects)
    return "Saved how #{projects.sole.name_for(current_user)} gets workers" if projects.one?

    "Saved how #{projects.size} projects get workers"
  end

  def accessible_project_ids
    @accessible_project_ids ||= Project.for_user(current_user).for_company(current_company).pluck(:id).to_set
  end

  # Only what is shown: a session of a project the viewer cannot open shows
  # nothing but whose it is.
  def preload_details(admissions)
    preload(admissions, terminal_session: :user)
    visible, hidden = admissions.map(&:terminal_session).partition { |session| accessible_project_ids.include?(session.project_id) }
    preload(visible, [ :project, { step_run: [ :step, { workflow_run: %i[workflow board_task] } ] } ])
    Sessions::Suspension.preload_for(hidden, current_user)
  end

  def preload(records, associations)
    ActiveRecord::Associations::Preloader.new(records: records, associations: associations).call
  end

  def running_row(admission)
    session = admission.terminal_session
    session_row(admission).merge(
      since: admission.admitted_at.iso8601,
      mine: session.user_id == current_user.id,
      can_suspend: can_suspend?(session),
      page_agent: session.page_agent?,
      suspending: session.finishing? && Sessions::Suspension.requested?(session)
    )
  end

  # Only of sessions the viewer may suspend: it is what they decide by, and each is an exec.
  def terminal_presence(running)
    by_session = Sessions::TerminalPresence.read(running.map(&:terminal_session).select { |session| can_suspend?(session) })
    running.filter_map do |admission|
      presence = by_session[admission.terminal_session_id]
      { id: admission.id, open: presence[:open], active_at: presence[:active_at]&.iso8601 } if presence
    end
  end

  def can_suspend?(session)
    Sessions::Suspension.allowed?(session, current_user) && Sessions::Suspension.possible?(session)
  end

  def session_row(admission)
    session = admission.terminal_session
    person = session.user&.name
    return { id: admission.id, project: nil, person: person } unless accessible_project_ids.include?(session.project_id)

    step_run = session.step_run
    run = step_run&.workflow_run
    task = run&.board_task
    {
      id: admission.id,
      project: { id: session.project_id, name: session.project.name },
      session_id: session.id,
      agent_session: session.agent_session?,
      person: person,
      workflow_name: run&.workflow&.name,
      step_name: step_run&.step&.name,
      task: task && { number: task.number, title: task.title }
    }
  end

  # Whoever sets how projects get workers sets it for a project hidden from them
  # too, which the table names for its owner (docs/design/project-visibility.md).
  def project_rows
    projects = (manages_workers? ? current_company.projects : Project.for_user(current_user).for_company(current_company)).to_a
    names = Project.names_for(projects, current_user)
    limits = SessionConcurrencyLimit.for_projects.where(scope_id: projects.map(&:id))
                                    .pluck(:scope_id, :guaranteed_sessions, :max_sessions, :set_before_split)
                                    .to_h { |id, *numbers| [ id, numbers ] }
    projects.map do |project|
      guaranteed, max, set_before_split = limits[project.id]
      { id: project.id, name: names[project.id], priority: project.worker_priority, guaranteed_sessions: guaranteed,
        max_sessions: max, set_before_split: set_before_split || false }
    end.sort_by { |row| row[:name].downcase }
  end

  def manages_workers?
    Web::Company::WorkersPolicy.new(policy_context, :workers).update?
  end
end
