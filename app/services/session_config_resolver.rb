# frozen_string_literal: true

class SessionConfigResolver
  attr_reader :session

  def self.resolve(session)
    new(session).resolve
  end

  def self.resolve_with_breakdown(session)
    new(session).resolve_with_breakdown
  end

  # The tools a workflow that inherits every project resource gets: the one definition, also read
  # by `validate_workflow`.
  def self.project_tool_ids(project)
    Tool.visible_for_project(project).pluck(:id)
  end

  def initialize(session)
    @session = session
  end

  def resolve
    {
      session_type: session_type,
      agent_runtime: resolve_agent_runtime,
      configured_agent_id: resolve_configured_agent_id,
      tool_ids: resolve_tool_ids,
      skill_ids: resolve_skill_ids,
      mcp_server_ids: resolve_mcp_server_ids,
      mcp_tool_limits: resolve_mcp_tool_limits,
      config_item_ids: agent_readable_config_item_ids,
      aws_oidc_role_ids: resolve_aws_oidc_role_ids,
      google_role_ids: resolve_google_role_ids,
      azure_role_ids: resolve_azure_role_ids,
      integration_ids: resolve_integration_ids,
      tracker_ids: resolve_tracker_ids,
      repository_ids: resolve_repository_ids,
      input_asset_ids: resolve_input_asset_ids,
      page_inputs: resolve_page_inputs,
      mode: resolve_mode,
      bmad_enabled: resolve_bmad_enabled
    }
  end

  def resolve_with_breakdown
    {
      session_type: session_type,
      agent_runtime: resolve_agent_runtime,
      agent_runtime_source: resolve_agent_runtime_source,
      configured_agent_id: resolve_configured_agent_id,
      tools: build_resource_breakdown(:tool_ids),
      skills: build_resource_breakdown(:skill_ids),
      mcp_servers: build_resource_breakdown(:mcp_server_ids),
      config_items: config_item_breakdown,
      aws_oidc_roles: aws_oidc_role_breakdown,
      google_roles: google_role_breakdown,
      azure_roles: azure_role_breakdown,
      integrations: integration_breakdown,
      trackers: tracker_breakdown,
      input_assets: build_input_asset_breakdown,
      repositories: build_repository_breakdown,
      mode: resolve_mode,
      bmad_enabled: resolve_bmad_enabled
    }
  end

  def resolve_bmad_enabled
    if standalone_session?
      session.bmad_enabled?
    else
      step&.bmad_enabled || false
    end
  end

  # Additive like tools and skills, NOT explicit-pick-wins like repositories: a
  # step that names one credential should still get the workflow's base set and,
  # when the workflow inherits, the project's.
  #
  # This resolves ENTITLEMENT, not delivery — nothing is injected into the
  # container. Public because the tool layer calls it directly.
  #
  # An attached MCP server that names a config item in a header or env value
  # (`config_item:NAME`) attaches that item too: its value reaches the session
  # through the server, so it is audited and redacted like any other. This is the
  # set those references resolve against; what the agent itself may read is
  # #agent_readable_config_item_ids.
  def resolve_config_item_ids
    (attached_config_item_ids + mcp_referenced_config_item_ids).uniq
  end

  # What `get_config_item` may decrypt, and what the context file names: the set
  # above less the items only a proxied server references. The MCP proxy fills in
  # that server's headers, so the agent never needs the value, and holding it would
  # let the agent call the server around its tool limit
  # (docs/design/mcp-step-tool-allowlist.md §4.2). Read here rather than from
  # `session.config_items`, which is empty for a workflow step.
  def agent_readable_config_item_ids
    (attached_config_item_ids + mcp_referenced_config_item_ids(proxied: false)).uniq
  end

  # Workflow steps only, and only by an explicit pick: `inherit_all_project_resources`
  # does not reach roles, because a role is production access
  # (docs/design/aws-oidc-integration.md §3, §7.2).
  def resolve_aws_oidc_role_ids
    return [] if standalone_session?

    ((workflow&.base_aws_oidc_role_ids || []) + (step&.aws_oidc_role_ids || [])).uniq
  end

  # As AWS roles: workflow steps only, by an explicit pick (docs/design/google-integration.md
  # decision 9).
  def resolve_google_role_ids
    return [] if standalone_session?

    ((workflow&.base_google_role_ids || []) + (step&.google_role_ids || [])).uniq
  end

  def resolve_azure_role_ids
    return [] if standalone_session?

    ((workflow&.base_azure_role_ids || []) + (step&.azure_role_ids || [])).uniq
  end

  # The session's integration set (docs/design/session-integrations.md §3): what was attached
  # explicitly, the integrations of its repositories, and the one it was started from. Tools and
  # gates read the set stored from this, never the project's integrations.
  #
  # Explicit means the session itself, or the workflow's base list plus the step's, additive and
  # NOT widened by `inherit_all_project_resources`: access to an external account is never implied.
  def resolve_integration_ids
    (explicit_integration_ids + repository_integration_ids + origin_integration_ids).uniq
  end

  # The session's tracker set (docs/design/session-trackers.md §4.3): what was attached explicitly
  # (the session itself, or the workflow's base list plus the step's, additive and NOT widened by
  # `inherit_all_project_resources`) plus the tracker the run was started from. The tracker_* tools
  # and their gate read the set stored from this, never the project's trackers. This is the only
  # place that computes the set.
  def resolve_tracker_ids
    (explicit_tracker_ids + origin_tracker_ids).uniq
  end

  # `proxied: false` leaves out the servers the MCP proxy carries.
  def mcp_referenced_config_item_ids(proxied: true)
    return [] unless project.present?

    ids = resolve_mcp_server_ids
    return [] if ids.blank?

    servers = MCPServer.visible_for_project(project).where(id: ids).to_a
    servers.reject!(&:proxied?) unless proxied
    names = servers.flat_map(&:config_item_refs).uniq
    return [] if names.empty?

    ConfigItem.visible_for_project(project).where(name: names).pluck(:id)
  end

  private

  def attached_config_item_ids
    return Array(session.config_item_ids) if standalone_session?

    ids = []
    ids += project_config_item_ids if workflow&.inherit_all_project_resources
    ids += workflow&.base_config_item_ids || []
    ids += step&.config_item_ids || []
    ids.uniq
  end

  def explicit_integration_ids
    return Array(session.integration_ids) if standalone_session?

    ((workflow&.base_integration_ids || []) + (step&.integration_ids || [])).uniq
  end

  def explicit_tracker_ids
    return Array(session.tracker_ids) if standalone_session?

    ((workflow&.base_tracker_ids || []) + (step&.tracker_ids || [])).uniq
  end

  # The tracker that started the run, as `Trackers::TriggerSupport.run_context` writes it under
  # `project_tracker_id`. Kept only when it is a tracker of the session's project: the id in a
  # run's shared_context is not trusted. A run exists only for a workflow session.
  def origin_tracker_ids
    return [] unless workflow_run && project

    id = workflow_run.shared_context.to_h.dig("tracker", "project_tracker_id").to_i
    return [] unless id.positive?

    TenantScope.owned(ProjectTracker, project: project).where(id: id).pluck(:id)
  end

  def tracker_breakdown
    explicit = explicit_tracker_ids
    from_origin = origin_tracker_ids
    { from_explicit: explicit, from_origin: from_origin, resolved: (explicit + from_origin).uniq }
  end

  # Derived, never attached twice: a repository already names its integration.
  def repository_integration_ids
    ids = resolve_repository_ids
    return [] if ids.blank?

    TenantScope.owned(Repository, project: project, company: SessionCompany.company_for(session))
               .where(id: ids).where.not(integration_id: nil).distinct.pluck(:integration_id)
  end

  # The Slack or Teams install that started the run, so a reply to the thread always works. The
  # tracker that started it is in the tracker set (origin_tracker_ids), not here: adding its
  # connection would widen the provider capabilities of a run that attached neither.
  def origin_integration_ids
    return [] unless workflow_run

    ids = [ workflow_run.shared_context.to_h.dig("chat", "integration_id") ].map(&:to_i).select(&:positive?)
    return [] if ids.empty?

    TenantScope.owned(Integration, project: project, company: SessionCompany.company_for(session)).where(id: ids).pluck(:id)
  end

  def integration_breakdown
    explicit = explicit_integration_ids
    from_repositories = repository_integration_ids
    from_origin = origin_integration_ids
    { from_explicit: explicit, from_repositories: from_repositories, from_origin: from_origin,
      resolved: (explicit + from_repositories + from_origin).uniq }
  end

  def config_item_breakdown
    breakdown = build_resource_breakdown(:config_item_ids)
    referenced = mcp_referenced_config_item_ids
    breakdown.merge(from_mcp_servers: referenced, resolved: (breakdown[:resolved] + referenced).uniq)
  end

  # --- Session navigation ---

  def user            = session.user
  # Per-company: credentials and the default runtime hang off the membership in
  # the session's company, never off the user (billing must not cross tenants).
  def membership      = (@membership ||= SessionCompany.membership_for(session))
  def credentials     = SessionCompany.agent_credentials_for(session)
  def project         = session.project
  def step_run        = session.step_run
  def workflow_run    = step_run&.workflow_run
  def workflow        = workflow_run&.workflow
  def step            = step_run&.step
  def board_task      = workflow_run&.board_task

  def workflow_session? = step_run.present?
  def board_triggered?  = workflow_session? && board_task.present?
  def standalone_session? = !workflow_session?

  def session_type
    if board_triggered?
      :board_triggered
    elsif workflow_session?
      :workflow
    else
      :standalone
    end
  end

  # --- Scalar resolution ---

  def resolve_agent_runtime
    return session.agent_type if standalone_session?

    step&.required_agent_runtime.presence ||
      workflow_run&.agent_runtime.presence ||
      Agents::RuntimeOrder.pick(credentials.to_a, membership&.runtime_order || [],
                                except: workflow_run&.runtimes_stopped_on || [])&.agent_type ||
      "claude_code"
  end

  def resolve_configured_agent_id
    return session.configured_agent_id if standalone_session?

    step&.agent_id
  end

  def resolve_mode
    return session.mode if standalone_session?

    auto = workflow_run.step_auto_run?(step.id)
    return "non_interactive" if auto == true
    return "non_interactive" if workflow_run.mode.non_interactive?
    return "non_interactive" if workflow_run.mode.mixed? && step.allow_non_interactive && auto != false

    "interactive"
  end

  # --- Set resolution (additive: project inherit_all + workflow base + step) ---

  def resolve_tool_ids
    return session.tool_ids if standalone_session?

    ids = []
    ids += project_tool_ids if workflow&.inherit_all_project_resources
    ids += workflow&.base_tool_ids || []
    ids += step&.tool_ids || []
    ids.uniq
  end

  def resolve_skill_ids
    return session.skill_ids if standalone_session?

    ids = []
    ids += project_skill_ids if workflow&.inherit_all_project_resources
    ids += workflow&.base_skill_ids || []
    ids += step&.skill_ids || []
    ids.uniq
  end

  def resolve_mcp_server_ids
    return session.mcp_server_ids if standalone_session?

    ids = []
    ids += project_mcp_server_ids if workflow&.inherit_all_project_resources
    ids += workflow&.base_mcp_server_ids || []
    ids += step&.mcp_server_ids || []
    ids.uniq
  end

  # The tool limits the session starts with: every route that carries one narrows,
  # and a server brought by `inherit_all_project_resources` alone has none.
  def resolve_mcp_tool_limits
    return session.mcp_tool_limits.to_h if standalone_session?

    MCP::ToolLimit.combine(resolve_mcp_server_ids, workflow&.base_mcp_tool_limits || {}, step&.mcp_tool_limits || {})
  end

  def resolve_repository_ids
    if workflow_session?
      workflow_session_repository_ids
    else
      session.repository_ids.presence || []
    end
  end

  def resolve_input_asset_ids
    if workflow_session?
      ids = []
      ids += workflow&.base_asset_ids || []
      ids += step&.asset_ids || []
      ids += workflow_run&.input_asset_ids || []
      ids += board_task_asset_ids
      ids.uniq
    else
      session.input_asset_ids
    end
  end

  # Page id => "read" or "edit". A step's own session also gets, for editing, the pages
  # its run made and those made on its board task (docs/design/interactive-pages.md §6.5).
  def resolve_page_inputs
    return session.session_pages.to_h { |input| [ input.page_id, input.access.to_s ] } unless workflow_session?

    inputs = {}
    ((workflow&.base_page_ids || []) + (step&.page_ids || [])).each { |id| inputs[id] = "read" }
    ((workflow&.base_edit_page_ids || []) + (step&.edit_page_ids || []) + made_page_ids).each { |id| inputs[id] = "edit" }
    inputs
  end

  # --- Helpers ---

  def made_page_ids
    scope = Page.none
    scope = scope.or(Page.where(workflow_run_id: workflow_run.id)) if workflow_run
    scope = scope.or(Page.where(board_task_id: board_task.id)) if board_task
    scope.where(project_id: project&.id).pluck(:id)
  end

  def project_tool_ids
    self.class.project_tool_ids(project)
  end

  def project_skill_ids
    Skill.visible_for_project(project).pluck(:id)
  end

  def project_mcp_server_ids
    MCPServer.visible_for_project(project).pluck(:id)
  end

  def project_config_item_ids
    return [] unless project.present?

    ConfigItem.visible_for_project(project).pluck(:id)
  end

  def project_repository_ids
    return [] unless project.present?

    Repository.visible_for_project(project).pluck(:id)
  end

  # --- Breakdown helpers for traceability ---

  def aws_oidc_role_breakdown
    return { from_session_direct: [], resolved: [] } if standalone_session?

    from_base = workflow&.base_aws_oidc_role_ids || []
    from_step = step&.aws_oidc_role_ids || []
    { from_project_inherit_all: [], from_workflow_base: from_base, from_step: from_step,
      resolved: (from_base + from_step).uniq }
  end

  def google_role_breakdown
    return { from_session_direct: [], resolved: [] } if standalone_session?

    from_base = workflow&.base_google_role_ids || []
    from_step = step&.google_role_ids || []
    { from_project_inherit_all: [], from_workflow_base: from_base, from_step: from_step,
      resolved: (from_base + from_step).uniq }
  end

  def azure_role_breakdown
    return { from_session_direct: [], resolved: [] } if standalone_session?

    from_base = workflow&.base_azure_role_ids || []
    from_step = step&.azure_role_ids || []
    { from_project_inherit_all: [], from_workflow_base: from_base, from_step: from_step,
      resolved: (from_base + from_step).uniq }
  end

  def resolve_agent_runtime_source
    return "session_direct" if standalone_session?
    return "step_required" if step&.required_agent_runtime.present?
    return "run_override" if workflow_run&.agent_runtime.present?
    return "runtime_order" if credentials.exists?

    "fallback"
  end

  def build_resource_breakdown(resource_type)
    if standalone_session?
      ids = session.public_send(resource_type)
      return { from_session_direct: ids, resolved: ids }
    end

    project_method = :"project_#{resource_type}"
    from_project = workflow&.inherit_all_project_resources ? send(project_method) : []
    base_method = :"base_#{resource_type}"
    from_base = workflow&.public_send(base_method) || []
    from_step = step&.public_send(resource_type) || []
    resolved = (from_project + from_base + from_step).uniq

    {
      from_project_inherit_all: from_project,
      from_workflow_base: from_base,
      from_step: from_step,
      resolved: resolved
    }
  end

  def build_input_asset_breakdown
    if standalone_session?
      ids = session.input_asset_ids
      return { from_session_direct: ids, resolved: ids }
    end

    from_base = workflow&.base_asset_ids || []
    from_step = step&.asset_ids || []
    from_run = workflow_run&.input_asset_ids || []
    from_board = board_task_asset_ids
    resolved = (from_base + from_step + from_run + from_board).uniq

    {
      from_workflow_base: from_base,
      from_step: from_step,
      from_run_user: from_run,
      from_board_task: from_board,
      resolved: resolved
    }
  end

  def build_repository_breakdown
    if standalone_session?
      ids = session.repository_ids.presence || []
      return { from_session_direct: ids, resolved: ids }
    end

    from_run = workflow_run&.repository_ids || []
    from_base = workflow&.base_repository_ids || []
    from_step = step&.repository_ids || []
    explicit = (from_run + from_base + from_step).uniq
    from_project_fallback = explicit.any? || !workflow_inherits_project_resources? ? [] : project_repository_ids

    {
      from_run: from_run,
      from_workflow_base: from_base,
      from_step: from_step,
      from_project_fallback: from_project_fallback,
      resolved: explicit.presence || from_project_fallback
    }
  end

  # Repositories are chosen, not inherited-by-default: an explicit pick at ANY
  # level is the whole answer. Unlike tools and skills, which are additive, adding
  # the project's repositories on top of a deliberate choice would widen it — pick
  # one repository and get all four. `inherit_all_project_resources` therefore acts
  # as a fallback for workflows that chose nothing, not as another summand.
  #
  # Nothing here asks how the run was triggered. A step needs the same code whether
  # a person pressed Run, a board column moved, or a cron fired.
  def workflow_session_repository_ids
    explicit = explicit_repository_ids
    return explicit if explicit.any?
    return project_repository_ids if workflow_inherits_project_resources?

    []
  end

  def explicit_repository_ids
    ids = []
    ids += workflow_run&.repository_ids || []
    ids += workflow&.base_repository_ids || []
    ids += step&.repository_ids || []
    ids.uniq
  end

  def workflow_inherits_project_resources?
    workflow&.inherit_all_project_resources == true
  end

  def board_task_asset_ids
    return [] unless board_task.present?

    # TaskAsset is a Shrine-uploaded file, not a reference to Asset.
    # When asset_id is added to task_assets, use: board_task.task_assets.where.not(asset_id: nil).pluck(:asset_id)
    []
  end
end
