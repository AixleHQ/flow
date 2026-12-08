# frozen_string_literal: true

class Web::Company::Projects::WorkflowsController < Web::Company::Projects::ApplicationController
  include RunnerOptions

  def index
    # `steps: :sub_steps` because StepResource serializes the sub-steps of every step;
    # `visible_steps` filters in Ruby so the preload survives (see Workflow#visible_steps).
    # Run counts come from attach_run_stats: includes(:runs) would load every historical run.
    workflows = Workflow.attach_run_stats(
      Workflow.visible_for_project(current_project).includes(:base_resource_links, steps: %i[sub_steps resource_links])
    )
    archived = Workflow.for_project(current_project).not_drafts.where.not(deleted_at: nil).order(deleted_at: :desc)

    render inertia: "Projects/Workflows/WorkflowsPage", props: {
      project: project_props,
      workflows: workflows.map { |w|
        WorkflowResource.new(w).to_h.merge(
          steps: w.visible_steps.map { |s| StepResource.new(s).to_h }
        )
      },
      archived_workflows: archived.map { |w| { id: w.id, name: w.name, archived_at: w.deleted_at } },
      configured_agents: current_project_membership&.configured_agents || [],
      default_agent_runtime: current_project_membership&.default_agent_runtime,
      # Company-scoped assets are shared with every project in the company and are
      # already offered by the assets page, the session form and the Aixle Builder.
      # `current_project.assets` walks the has_many and sees project-owned rows only,
      # so the workflow builder was the one picker that could not reach them.
      assets: InertiaRails.defer(group: "resources") {
        Asset.accessible_from_project(current_project).map { |r| AssetPickerResource.new(r).to_h }
      },
      repositories: InertiaRails.defer(group: "resources") {
        Repository.visible_for_project(current_project).map { |r| PickerResource.new(r).to_h }
      },
      # Names and types only — a config item's value never reaches a prop.
      config_items: InertiaRails.defer(group: "resources") {
        ConfigItem.visible_for_project(current_project).map { |r| ConfigItemPickerResource.new(r).to_h }
      },
      aws_oidc_roles: InertiaRails.defer(group: "resources") { aws_oidc_role_options },
      google_roles: InertiaRails.defer(group: "resources") { google_role_options },
      azure_roles: InertiaRails.defer(group: "resources") { azure_role_options },
      integrations: InertiaRails.defer(group: "resources") { integration_options },
      agent_models: InertiaRails.defer(group: "resources") {
        current_project_membership&.agent_models_for_props || []
      },
      runners: InertiaRails.defer(group: "resources") { runner_options }
    }
  end

  def builder
    workflow = Workflow.for_project(current_project).find(params[:id])
    return redirect_to draft_company_project_workflow_path(current_project, workflow.draft_of_id) if workflow.draft?

    render_builder(workflow)
  end

  # The live workflow's open draft, in the same builder (docs/design/workflow-drafts.md).
  def draft
    workflow = Workflow.for_project(current_project).not_drafts.find(params[:id])
    draft = workflow.open_draft
    unless draft
      return redirect_to builder_company_project_workflow_path(current_project, workflow),
                         alert: "This workflow has no open draft"
    end

    render_builder(draft)
  end

  def create
    workflow = current_project.workflows.new(workflow_params)
    if save_versioned(workflow) { workflow.save! }
      redirect_to company_project_workflows_path(current_project), notice: "Workflow created"
    else
      redirect_to company_project_workflows_path(current_project), alert: workflow.errors.full_messages.join(", ")
    end
  end

  # The Edit dialog on the workflows page. Goes through WorkflowService so a
  # `config` edit merges into the existing hash instead of replacing it — the
  # same write the builder's autosave performs through the API.
  def update
    workflow = current_project.workflows.active.find(params[:id])

    if WorkflowService.update(workflow: workflow, params: workflow_params, actor: version_actor)
      redirect_to company_project_workflows_path(current_project), notice: "Workflow updated"
    else
      redirect_to company_project_workflows_path(current_project), alert: workflow.errors.full_messages.join(", ")
    end
  end

  def destroy
    workflow = current_project.workflows.active.find(params[:id])
    Versions.archive!(workflow, actor: version_actor)
    redirect_to company_project_workflows_path(current_project), notice: "Workflow archived"
  rescue ActiveRecord::RecordNotDestroyed => e
    redirect_to company_project_workflows_path(current_project), alert: e.message
  end

  def publish
    workflow = current_project.workflows.not_drafts.find(params[:id])
    workflow.publish!(current_user)
    redirect_to company_project_workflows_path(current_project), notice: "Workflow published to catalog"
  end

  def unpublish
    workflow = current_project.workflows.find(params[:id])

    unless current_project_membership&.admin? || workflow.published_by_id == current_user.id
      redirect_to company_project_workflows_path(current_project), alert: "Only the publisher or an admin can unpublish"
      return
    end

    workflow.unpublish!
    redirect_to company_project_workflows_path(current_project), notice: "Workflow removed from catalog"
  end

  def duplicate
    source = Workflow.visible_for_project(current_project).find(params[:id])
    duplicator = WorkflowDuplicator.new(source, target_scope: current_project, actor: version_actor)
    copy = duplicator.duplicate!
    flash[:needs_setup] = duplicator.summary[:needs_setup] if duplicator.summary
    redirect_to builder_company_project_workflow_path(current_project, copy)
  end

  private

  def render_builder(workflow)
    ActiveRecord::Associations::Preloader.new(
      records: [ workflow ], associations: [ :base_resource_links, { steps: %i[sub_steps resource_links] } ]
    ).call
    render inertia: "Projects/Workflows/BuilderPage", props: {
      project: project_props,
      workflow: WorkflowResource.new(workflow).to_h,
      steps: workflow.visible_steps.map { |s| StepResource.new(s).to_h },
      read_only: workflow.archived? || workflow.scope_type == "Company" || !project_permissions_props[:canExecute],
      draft: workflow.draft? ? nil : open_draft_props(workflow),
      draft_of: workflow.draft? ? draft_of_props(workflow) : nil,
      active_trigger_count: workflow.draft? ? 0 : active_trigger_count(workflow),
      issues: DataFlow::Check.for_workflow(workflow, project: current_project).issues.map(&:as_json),
      board_columns: current_project.board&.board_columns&.includes(column_workflow_binding: :workflow)&.map { |c|
        { id: c.id, name: c.name, bound_workflow_name: c.column_workflow_binding&.workflow&.name }
      } || [],
      # Detached ones too: a trigger keeps the tracker it names through a detach.
      # The same list is the Trackers picker of the builder (docs/design/session-trackers.md §5.1).
      trackers: ProjectTracker.for_project(current_project).for_picker.order(:created_at).map { |t| TrackerPickerResource.new(t).to_h },
      chat_providers: Chat.trigger_options(current_project),
      # Page inputs, and the warning on `page_chat_enable` in a workflow that text from
      # outside can start (docs/design/interactive-pages.md §6.5, T26).
      pages: InertiaRails.defer(group: "resources") {
        Page.where(project: current_project).with_state(:enabled, :paused).order(:title).map { |page| { id: page.id, name: page.title } }
      },
      page_chat_enable_tool_id: Tool.not_deleted.code_source.find_by(name: "page_chat_enable")&.id,
      external_trigger: workflow.trigger_bindings.where(enabled: true)
                                .where("event_type = ? OR event_type LIKE ?", TriggerBinding::EMAIL_EVENT_TYPE,
                                       "#{TriggerBinding::WEBHOOK_EVENT_PREFIX}%").exists?,
      trigger_repositories: PullRequests.trigger_repositories(current_project),
      email_triggers_available: EmailTriggers::Config.configured?,
      configured_agents: current_project_membership&.configured_agents || [],
      default_agent_runtime: current_project_membership&.default_agent_runtime,
      agents: InertiaRails.defer(group: "resources") {
        Agent.visible_for_project(current_project).map { |r| PickerResource.new(r).to_h }
      },
      tools: InertiaRails.defer(group: "resources") {
        Tool.visible_for_project(current_project).map { |r| ToolPickerResource.new(r).to_h }
      },
      # Tag groups the picker offers as collapsible sections (e.g. "Board
      # management" attaches every board tool from its header, or one tool at a
      # time from the rows under it), resolved to this project's tool ids.
      tool_groups: InertiaRails.defer(group: "resources") {
        Tools::PickerGroups.for_project(current_project)
      },
      skills: InertiaRails.defer(group: "resources") {
        Skill.visible_for_project(current_project).map { |r| SkillPickerResource.new(r).to_h }
      },
      mcp_servers: InertiaRails.defer(group: "resources") {
        MCPServer.visible_for_project(current_project).map { |r| MCPServerPickerResource.new(r).to_h }
      },
      # Company-scoped assets are shared with every project in the company and are
      # already offered by the assets page, the session form and the Aixle Builder.
      # `current_project.assets` walks the has_many and sees project-owned rows only,
      # so the workflow builder was the one picker that could not reach them.
      assets: InertiaRails.defer(group: "resources") {
        Asset.accessible_from_project(current_project).map { |r| AssetPickerResource.new(r).to_h }
      },
      repositories: InertiaRails.defer(group: "resources") {
        Repository.visible_for_project(current_project).map { |r| PickerResource.new(r).to_h }
      },
      # Names and types only — a config item's value never reaches a prop.
      config_items: InertiaRails.defer(group: "resources") {
        ConfigItem.visible_for_project(current_project).map { |r| ConfigItemPickerResource.new(r).to_h }
      },
      aws_oidc_roles: InertiaRails.defer(group: "resources") { aws_oidc_role_options },
      google_roles: InertiaRails.defer(group: "resources") { google_role_options },
      azure_roles: InertiaRails.defer(group: "resources") { azure_role_options },
      integrations: InertiaRails.defer(group: "resources") { integration_options },
      agent_models: InertiaRails.defer(group: "resources") {
        current_project_membership&.agent_models_for_props || []
      },
      runners: InertiaRails.defer(group: "resources") { runner_options(including: workflow.owned_runner) }
    }
  end

  def integration_options
    Integration.attachable_for_project(current_project).map { |integration| IntegrationPickerResource.new(integration).to_h }
  end

  def aws_oidc_role_options
    AwsOidcRole.for_project(current_project).order(:name).map { |role| AwsOidcRolePickerResource.new(role).to_h }
  end

  def google_role_options
    GoogleRole.for_project(current_project).order(:name).map { |role| GoogleRolePickerResource.new(role).to_h }
  end

  def azure_role_options
    AzureRole.for_project(current_project).order(:name).map { |role| AzureRolePickerResource.new(role).to_h }
  end

  def open_draft_props(workflow)
    draft = workflow.open_draft
    return nil unless draft

    latest = draft.entity_versions.reorder(number: :desc).includes(:author).first
    { id: draft.id, updated_at: latest&.created_at || draft.updated_at, updated_by: latest&.author&.name }
  end

  def draft_of_props(draft)
    live = draft.draft_of
    { id: live.id, name: live.name, current_version_number: live.current_version_number,
      base_version_number: draft.draft_base_version }
  end

  # What runs the live workflow without anyone opening it: the triggers that are on, and
  # the board columns bound to it.
  def active_trigger_count(workflow)
    workflow.trigger_bindings.where(enabled: true).count + workflow.column_workflow_bindings.count
  end

  def save_versioned(record, &)
    Versions.save!(record, actor: version_actor, &)
    true
  rescue ActiveRecord::RecordInvalid
    false
  end

  def workflow_params
    params.require(:workflow).permit(:name, :description, config: {})
  end
end
