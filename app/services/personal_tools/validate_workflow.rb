# frozen_string_literal: true

module PersonalTools
  class ValidateWorkflow < Base
    tool do
      display_name "Validate Workflow"
      description "Check a workflow before it runs: every step has instructions, linked agents, " \
                  "tools, skills, MCP servers, assets, repositories, config items, AWS roles, integrations and trackers exist " \
                  "and are enabled in this project, dependencies form no cycle, every step allows " \
                  "non-interactive runs when a trigger launches the workflow unattended, every " \
                  "@ reference ({{asset:…}}, {{output:…}}, {{step:…}}, {{mcp:…}}, {{tool:…}}, {{skill:…}}, " \
                  "{{config_item:…}}) resolves and is attached or " \
                  "upstream, and declared input/output names can be met. " \
                  "Returns errors (must fix) and warnings (worth a look)."
      audience :user
      tags :workflows
      read_only
      returns workflow_id: :integer, name: :string, valid: :boolean, steps_count: :integer,
              errors: [ :string ], warnings: [ :string ]
      param :project_id, type: :integer, description: "Project id.", required: true
      param :workflow_id, type: :integer, description: "Workflow id.", required: true
    end

    LINKS = {
      tool_ids: ->(project) { Tool.visible_for_project(project) },
      skill_ids: ->(project) { Skill.visible_for_project(project) },
      mcp_server_ids: ->(project) { MCPServer.visible_for_project(project) },
      asset_ids: ->(project) { Asset.visible_for_project(project) },
      repository_ids: ->(project) { Repository.visible_for_project(project) },
      config_item_ids: ->(project) { ConfigItem.visible_for_project(project) },
      aws_oidc_role_ids: ->(project) { AwsOidcRole.for_project(project).where(integrations: { status: "active" }) },
      google_role_ids: ->(project) { GoogleRole.for_project(project).where(integrations: { status: "active" }) },
      azure_role_ids: ->(project) { AzureRole.for_project(project).where(integrations: { status: "active" }) },
      integration_ids: ->(project) { TenantScope.owned(Integration, project: project).attachable.active },
      tracker_ids: ->(project) { TenantScope.owned(ProjectTracker, project: project).attached },
      page_ids: ->(project) { Page.live.where(project: project) },
      edit_page_ids: ->(project) { Page.live.where(project: project) }
    }.freeze

    # The providers a tool's `requires_integration` can be met by from an attached integration.
    ATTACHED_REQUIREMENTS = { "coder" => %w[coder], "chat" => %w[slack teams] }.freeze

    def execute
      project = find_project!
      authorize!(project, :show?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      workflow = find_workflow!(project)

      errors = []
      warnings = []
      steps = workflow.steps.not_deleted.includes(:resource_links).order(:position).to_a
      errors << "Workflow has no steps" if steps.empty?
      unattended = unattended_triggers(workflow)

      steps.each do |step|
        errors << "Step '#{step.name}' has no instructions" if step.instructions.blank?
        check_agent(project, step, errors, warnings)
        check_links(project, step, errors)
        check_integrations(project, workflow, step, warnings)
        check_trackers(project, workflow, step, warnings)
        if unattended.any? && !step.allow_non_interactive
          errors << "Step '#{step.name}' must allow non-interactive runs — the workflow is launched " \
                    "unattended by #{unattended.to_sentence}"
        end
        missing_deps = step.depends_on_step_ids - steps.map(&:id)
        missing_deps.each { |id| errors << "Step '#{step.name}' depends on step #{id}, which is not in this workflow" }
      end
      errors << "Step dependencies form a cycle" if cycle?(steps)
      data_flow = DataFlow::Check.for_workflow(workflow, project: project)
      errors.concat(data_flow.errors.map(&:message))
      warnings.concat(data_flow.warnings.map(&:message))

      success(workflow_id: workflow.id, name: workflow.name, valid: errors.empty?,
              steps_count: steps.size, errors: errors, warnings: warnings)
    end

    private

    def unattended_triggers(workflow)
      columns = workflow.column_workflow_bindings.where(trigger_mode: "auto").includes(:board_column)
                        .map { |b| "board column '#{b.board_column.name}'" }
      events = workflow.trigger_bindings.where(enabled: true).map { |b| "trigger '#{b.name.presence || b.event_type}'" }
      columns + events
    end

    def check_agent(project, step, errors, warnings)
      if step.agent_id.blank?
        warnings << "Step '#{step.name}' has no agent — it runs with the default persona"
      elsif !Agent.visible_for_project(project).exists?(step.agent_id)
        errors << "Step '#{step.name}' uses agent #{step.agent_id}, which is not an agent of this project"
      end
    end

    def check_links(project, step, errors)
      LINKS.each do |field, visible|
        ids = Array(step.public_send(field)).map(&:to_i)
        next if ids.empty?

        (ids - visible.call(project).where(id: ids).pluck(:id)).each do |id|
          errors << "Step '#{step.name}' links #{field.to_s.delete_suffix('_ids').tr('_', ' ')} " \
                    "#{id}, which is missing, disabled or not in this project"
        end
      end
    end

    # A tool served only with an integration of its provider attached to the session: warn when
    # the workflow and the step attach none, since the tool would not be offered.
    def check_integrations(project, workflow, step, warnings)
      attached = TenantScope.owned(Integration, project: project)
                            .where(id: workflow.base_integration_ids + step.integration_ids).pluck(:provider).map(&:to_s)
      tools = TenantScope.owned(Tool, project: project)
                         .where(source: "code", id: workflow.base_tool_ids + step.tool_ids, requires_integration: ATTACHED_REQUIREMENTS.keys)
      tools.each do |tool|
        next if (ATTACHED_REQUIREMENTS.fetch(tool.requires_integration) & attached).any?

        warnings << "Step '#{step.name}' uses tool #{tool.name}, which needs a #{tool.requires_integration.tr('_', ' ')} " \
                    "integration attached to the workflow or the step (list_integrations)"
      end
    end

    # The tracker_* tools work only with the trackers of the session's set
    # (docs/design/session-trackers.md §5.1): warn when a step has the tools and no tracker is attached.
    def check_trackers(project, workflow, step, warnings)
      return if (workflow.base_tracker_ids + step.tracker_ids).any?

      # A workflow that inherits every project resource gets the project's tools too.
      tool_ids = workflow.base_tool_ids + step.tool_ids
      tool_ids += SessionConfigResolver.project_tool_ids(project) if workflow.inherit_all_project_resources
      tools = TenantScope.owned(Tool, project: project)
                         .where(source: "code", id: tool_ids, requires_integration: Trackers::CAPABILITY)
      return unless tools.exists?

      warnings << "Step '#{step.name}' has tracker tools, but no tracker is attached to the workflow or the step " \
                  "(list_trackers): the tools would find no tracker"
    end

    def cycle?(steps)
      by_id = steps.index_by(&:id)
      state = {}
      visit = lambda do |step|
        return true if state[step.id] == :visiting
        return false if state[step.id] == :done

        state[step.id] = :visiting
        cyclic = step.depends_on_step_ids.any? { |dep| by_id[dep] && visit.call(by_id[dep]) }
        state[step.id] = :done
        cyclic
      end
      steps.any? { |step| visit.call(step) }
    end
  end
end
