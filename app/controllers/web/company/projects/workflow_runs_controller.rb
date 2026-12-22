# frozen_string_literal: true

class Web::Company::Projects::WorkflowRunsController < Web::Company::Projects::ApplicationController
  # Runs and sessions are one list now — this route only exists so old links and
  # bookmarks land somewhere sensible.
  def index
    redirect_to company_project_sessions_path(current_project, type: "run")
  end

  def show
    run = WorkflowRun.where(project: current_project)
                     .includes(
                       step_runs: [ { sub_step_runs: :sub_step }, :step, :terminal_session, :workflow_version, :runner ],
                       workflow: { steps: :sub_steps },
                       workflow_run_assets: { produced_by_step_run: :step }
                     )
                     .find(params[:id])
    read_notifications_about(run, *run.step_runs)

    render inertia: "Projects/WorkflowRuns/ShowPage", props: {
      project: project_props,
      run: WorkflowRunResource.new(run, params: { viewer: current_user }).to_h,
      assets: run.workflow_run_assets.map { |wra| WorkflowRunAssetResource.new(wra).to_h },
      admission_waits: admission_waits_for(run),
      cable_stream: inertia_cable_stream(run)
    }
  end

  # Why each of the run's queued sessions waits and where it stands, by
  # session id; where we host only.
  def admission_waits_for(run)
    queued = run.step_runs.filter_map(&:terminal_session).select { |session| session.state == "queued" }
    SessionAdmissionForecast.waits_by_session(current_project.company_id, queued.map(&:id))
                            .map { |session_id, wait| wait.merge(session_id: session_id) }
  end

  # Polled by the product tour to tell the member when their first run is done.
  def status
    run = current_project.workflow_runs.find(params[:id])
    render json: run_status(run)
  end

  # Polled by the product tour for the run a card's move into a trigger column started; null until
  # the trigger has created it.
  def latest
    run = current_project.workflow_runs.where(board_task_id: params[:task_id]).order(id: :desc).first
    render json: run && run_status(run)
  end

  def create
    workflow = Workflow.editable_for_project(current_project).find(workflow_run_params[:workflow_id])

    run = WorkflowService.start(
      workflow: workflow,
      project: current_project,
      user: current_user,
      source: :web,
      mode: workflow_run_params[:mode]&.to_sym || :interactive,
      overrides: workflow_run_params[:step_overrides] || {},
      input_asset_ids: workflow_run_params[:input_asset_ids] || [],
      repository_ids: workflow_run_params[:repository_ids] || [],
      agent_runtime: workflow_run_params[:agent_runtime],
      requested_model: workflow_run_params[:requested_model],
      **runner_pick
    )

    if run.persisted?
      redirect_to company_project_workflow_run_path(current_project, run)
    else
      redirect_back(
        fallback_location: company_project_workflow_runs_path(current_project),
        inertia: { errors: run.errors },
        alert: run.errors.full_messages.to_sentence.presence || "Could not start the workflow run."
      )
    end
  end

  def cancel
    run = current_project.workflow_runs.find(params[:id])
    WorkflowService.cancel(run: run, by: current_user)
    redirect_to company_project_workflow_run_path(current_project, run)
  end

  def approve_step
    run = current_project.workflow_runs.find(params[:id])
    current_step = resolve_step_run(run)
    result = WorkflowService.approve_step(step_run: current_step, by: current_user) if current_step
    redirect_to company_project_workflow_run_path(current_project, run), alert: (result[:error] if result && !result[:ok])
  end

  def retry_step
    run = current_project.workflow_runs.find(params[:id])
    step_run = resolve_step_run(run) || run.latest_failed_step_run

    if step_run&.retryable?
      result = WorkflowService.retry_step(step_run: step_run, by: current_user)
      # A retry on an already-closed run starts a brand-new run (result[:run]);
      # a live in-place retry stays on the same run.
      redirect_to company_project_workflow_run_path(current_project, result[:run] || run),
        alert: (result[:error] unless result[:ok])
    else
      redirect_to company_project_workflow_run_path(current_project, run)
    end
  end

  def skip_step
    run = current_project.workflow_runs.find(params[:id])
    current_step = resolve_step_run(run)
    result = WorkflowService.skip_step(step_run: current_step, reason: params[:reason], by: current_user) if current_step
    redirect_to company_project_workflow_run_path(current_project, run), alert: (result[:error] if result && !result[:ok])
  end

  private

  # The generic "You are not authorized" flash is right for a role denial and
  # wrong here: nothing about the person's role changed, they are simply not the
  # one running this. Say so, and land them back on the run instead of wherever
  # they came from.
  def user_not_authorized
    run = accessible_run
    return super if run.nil? || run.controllable_by?(current_user)
    # A read-only member is refused for their role, not for whose run this is —
    # telling them "it isn't yours" would imply that starting it themselves
    # would have helped.
    return super if read_only_in?(run.project)

    redirect_to company_project_workflow_run_path(run.project, run),
      alert: "This run was started by #{run.user&.name.presence || 'someone else'} — only they or a company admin can control it."
  end

  # Deliberately re-looked-up (not #current_project): this runs from a rescue
  # handler, where the action's own lookup may never have happened, and a
  # missing/unreachable project must fall back to the generic flash rather than
  # raise inside the handler.
  def accessible_run
    project = Project.for_user(current_user).find_by(id: params[:project_id])
    project&.workflow_runs&.find_by(id: params[:id])
  end

  def read_only_in?(project)
    membership = current_user.active_memberships.find { |m| m.company_id == project.company_id }
    membership.nil? || membership.viewer?
  end

  # A DAG run can have more than one step active at once, so the client names
  # which one it means. Falls back to the old single-"current step" behavior
  # for callers that don't pass it.
  def resolve_step_run(run)
    return run.step_runs.find(params[:step_run_id]) if params[:step_run_id].present?

    run.current_step_run
  end

  # Sent only when the drawer's "Runs on" select is shown; null is a pick of
  # hosted. Absent, the run takes its workflow's runner (DESIGN.md §3.3).
  def runner_pick
    run_params = params.require(:workflow_run)
    run_params.key?(:runner_id) ? { runner_id: run_params[:runner_id].presence } : {}
  end

  def workflow_run_params
    permitted = params.require(:workflow_run).permit(:workflow_id, :mode, :agent_runtime, :requested_model, input_asset_ids: [], repository_ids: [])
    permitted[:step_overrides] = normalized_step_overrides(params[:workflow_run][:step_overrides])
    permitted
  end

  # step_overrides is a free-form JSONB map {step_id => override}. Build an
  # explicit schema instead of passing to_unsafe_h through: keys must be integer
  # step IDs, and `auto_run` is the ONLY field the engine ever reads from an
  # override (workflow_run#step_auto_run?, WorkflowService#validate_mode!,
  # PrepareStepListActivity). Anything else is dropped so no unfiltered value
  # reaches the workflow engine (F16).
  def normalized_step_overrides(raw)
    return {} unless raw.respond_to?(:to_unsafe_h)

    raw.to_unsafe_h.each_with_object({}) do |(step_id, override), acc|
      next unless step_id.to_s.match?(/\A\d+\z/) && override.is_a?(Hash)

      clean = {}
      clean["auto_run"] = ActiveModel::Type::Boolean.new.cast(override["auto_run"]) if override.key?("auto_run")
      acc[step_id.to_s] = clean
    end
  end

  def run_status(run)
    paused_session = run.ended? ? nil : run.auth_paused_session
    { id: run.id, state: run.state, finished: run.ended?,
      auth_pause: paused_session && { agent_type: paused_session.agent_type } }
  end
end
