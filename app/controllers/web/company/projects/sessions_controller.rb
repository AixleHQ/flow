# frozen_string_literal: true

class Web::Company::Projects::SessionsController < Web::Company::Projects::ApplicationController
  include SessionListQuery
  include RunnerOptions

  ROWS_LIMIT = 100

  # The unified Sessions & Runs list. Standalone sessions and workflow runs are
  # one feed here; /workflow_runs redirects to this action.
  def index
    feed = SessionsRunsFeed.new(
      project: current_project,
      viewer: current_user,
      filters: feed_filters,
      type: list_type,
      query: list_query
    )
    result = feed.page(page: [ (params[:page] || 1).to_i, 1 ].max, limit: per_page)

    render inertia: "Projects/Sessions/SessionsRunsPage", props: {
      project: project_props,
      entries: InertiaRails.scroll(result.pagy) { result.entries.map { |entry| serialize_entry(entry) } },
      filters: feed_filters.merge(type: list_type),
      query: list_query.merge(s: feed.sort.to_s),
      total: result.pagy.count,
      user_options: feed.user_options,
      workflow_options: feed.workflow_options,
      task_options: feed.task_options,
      # Both create flows are drawers on this page now, so their option lists
      # live here — but only a user who actually opens a drawer pays for them.
      create_options: InertiaRails.optional { create_options },
      cable_stream: inertia_cable_stream(current_project, :sessions_runs)
    }
  end

  # The entries a live list asks back for after an update signal: standalone
  # sessions by id, and runs by id (a run entry carries its step sessions).
  def rows
    session_ids = Array(params[:session_ids]).map(&:to_i).uniq.first(ROWS_LIMIT)
    run_ids = Array(params[:run_ids]).map(&:to_i).uniq.first(ROWS_LIMIT)
    sessions = current_project.terminal_sessions.includes(:user)
                              .where(id: session_ids, session_type: SessionsRunsFeed::TOP_LEVEL_SESSION_TYPES)
    runs = current_project.workflow_runs.includes(:user, :team, :workflow, :board_task, step_runs: [ :step, { terminal_session: :user } ])
                          .where(id: run_ids)
    entries = sessions.map { |s| SessionsRunsFeed::Entry.new(kind: "session", record: s) } +
              runs.map { |r| SessionsRunsFeed::Entry.new(kind: "run", record: r) }

    render json: { entries: entries.map { |entry| serialize_entry(entry) } }
  end

  def new
    render inertia: "Projects/Sessions/NewPage", props: {
      project: project_props,
      **create_options.except(:workflows)
    }
  end

  def show
    session = current_project.terminal_sessions
                      .includes(:user, :output_assets, step_run: [ :step, { workflow_run: :workflow } ])
                      .find(params[:id])
    authorize_session_visibility!(session)

    render inertia: "Projects/Sessions/ShowPage", props: {
      project: project_props,
      session: TerminalSessionResource.new(session, params: { viewer: current_user }).to_h,
      **admission_props(session),
      workflow_context: workflow_context_for(session),
      cable_stream: inertia_cable_stream(session)
    }
  end

  private

  # A workflow-step session shows the run it belongs to in its breadcrumb, and
  # says "Step 2 of 4" instead of "Standalone session". Nil for a standalone.
  def workflow_context_for(session)
    step_run = session.owning_step_run
    return nil if step_run.nil?

    run = step_run.workflow_run
    {
      run_id: run.id,
      run_name: run.workflow&.name,
      run_path: company_project_workflow_run_path(current_project, run),
      step_name: step_run.step&.name,
      step_position: step_run.step&.position,
      steps_total: run.step_runs_count
    }
  end

  def serialize_entry(entry)
    if entry.kind == "session"
      SessionListEntryResource.new(entry.record, params: { viewer: current_user }).to_h
    else
      RunListEntryResource.new(entry.record).to_h
    end
  end

  def list_type
    SessionsRunsFeed::TYPES.include?(params[:type]) ? params[:type] : "all"
  end

  def feed_filters
    {
      search: params[:search].presence,
      agent_type: params[:agent_type].presence,
      status: params[:status].presence,
      user_id: params[:user_id].presence,
      workflow_id: params[:workflow_id].presence,
      task_number: params[:task_number].presence
    }.compact
  end

  def create_options
    agents = Agent.visible_for_project(current_project)
    tools = Tool.visible_for_project(current_project)
    skills = Skill.visible_for_project(current_project)
    mcp_servers = MCPServer.visible_for_project(current_project)
    assets = Asset.accessible_from_project(current_project).includes(:versions)
    repositories = Repository.visible_for_project(current_project)
    config_items = ConfigItem.visible_for_project(current_project)

    {
      agents: agents.map { |a| { id: a.id, name: a.title.presence || a.name } },
      tools: tools.map { |t| { id: t.id, name: t.display_name.presence || t.name } },
      # Tag groups the picker offers as collapsible sections ("Board management"
      # attaches every board tool from its header, or one tool at a time from the
      # rows under it), the same ones the workflow builder offers.
      tool_groups: Tools::PickerGroups.for_project(current_project),
      skills: skills.map { |s| { id: s.id, name: s.title.presence || s.name } },
      mcp_servers: mcp_servers.map { |m| { id: m.id, name: m.name, transport: m.transport.to_s } },
      assets: assets.map { |a| { id: a.id, name: a.folder.present? ? "#{a.folder}/#{a.name}" : a.name, folder: a.folder } },
      repositories: repositories.map { |r| { id: r.id, name: r.display_name } },
      # Names and types only — a config item's value never reaches a prop.
      config_items: config_items.map { |c| ConfigItemPickerResource.new(c).to_h },
      # What a session can act through is chosen here: omitted means none (docs/design/session-integrations.md
      # §5.1), so the form starts from what the project's workflows get by default.
      integrations: Integration.attachable_for_project(current_project).map { |i| IntegrationPickerResource.new(i).to_h },
      default_integration_ids: Integrations::Defaults.ids(current_project),
      # Omitted means none (docs/design/session-trackers.md §5.1), and the form preselects the primary tracker only.
      trackers: ProjectTracker.for_project(current_project).attached.for_picker.order(:id).map { |t| TrackerPickerResource.new(t).to_h },
      default_tracker_ids: Trackers::Defaults.ids(current_project),
      pages: page_options,
      agent_models: current_project_membership&.agent_models_for_props || [],
      configured_agents: current_project_membership&.configured_agents || [],
      default_agent_runtime: current_project_membership&.default_agent_runtime,
      workflows: runnable_workflows,
      runners: runner_options,
      # Cost is shown on every screen AFTER a session runs and nowhere on the
      # screen where the spend is actually committed. These two numbers put the
      # decision in context: what a session on this runtime has typically cost,
      # and what has already been spent this month.
      cost_hint: session_cost_hint
    }
  end

  def page_options
    return [] unless Pages::Availability.enabled_for?(current_project)

    Page.live.where(project: current_project).order(:title).map { |page| { id: page.id, name: page.title } }
  end

  # The Run Workflow drawer needs each workflow's steps to render the Custom
  # execution mode. It reads id, name, and those step fields only — WorkflowResource
  # would count and load every run of every workflow.
  def runnable_workflows
    Workflow.visible_for_project(current_project).includes(:base_resource_links, steps: %i[sub_steps resource_links]).map do |workflow|
      {
        id: workflow.id,
        name: workflow.name,
        runner_id: workflow.runner_id,
        integration_ids: workflow.base_integration_ids,
        tracker_ids: workflow.base_tracker_ids,
        steps: workflow.visible_steps.map { |step| StepResource.new(step).to_h }
      }
    end
  end

  # Average cost per finished session, per agent runtime, over the last 30 days
  # in this project — plus this user's month-to-date spend across the company.
  def session_cost_hint
    finished = current_project.terminal_sessions
                              .finished
                              .where("terminal_sessions.created_at > ?", 30.days.ago)
                              .where("cost_cents > 0")

    averages = finished.group(:agent_type).average(:cost_cents).transform_values { |c| c.to_f.round }

    {
      avg_cost_cents_by_runtime: averages,
      month_to_date_cents: current_project.terminal_sessions
                                          .where(user_id: current_user.id)
                                          .where("terminal_sessions.created_at >= ?", Time.current.beginning_of_month)
                                          .sum(:cost_cents)
    }
  end
end
