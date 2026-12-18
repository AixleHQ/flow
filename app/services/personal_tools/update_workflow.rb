# frozen_string_literal: true

module PersonalTools
  class UpdateWorkflow < Base
    tool do
      display_name "Update Workflow"
      description "Update a workflow's name, description and base resources (tools/skills/MCP servers/" \
                  "config items/AWS roles/repositories/assets granted to every step, or the flag that " \
                  "grants all of the project's). Read the current values with get_workflow first."
      audience :user
      tags :workflows
      param :project_id, type: :integer, description: "Project id.", required: true
      param :workflow_id, type: :integer, description: "Workflow id.", required: true
      param :name, type: :string, description: "Updated workflow name."
      param :description, type: :string, description: "Updated workflow description."
      param :base_tool_ids, type: :array,
            description: "Tool ids granted to every step of this workflow. Replaces the whole list — " \
                         "read the current value with get_workflow first.",
            items: { type: "integer" }
      param :base_skill_ids, type: :array,
            description: "Skill ids injected into every step of this workflow. Replaces the whole list — " \
                         "read the current value with get_workflow first.",
            items: { type: "integer" }
      param :base_mcp_server_ids, type: :array,
            description: "MCP server ids available to every step of this workflow. Replaces the whole list — " \
                         "read the current value with get_workflow first. A server that stays on the list keeps its tool limit.",
            items: { type: "integer" }
      param(:base_mcp_tool_limits, type: :object,
                                   description: "#{MCP::ToolLimit.param_doc('base_mcp_server_ids', 'get_workflow')} " \
                                                "A step's own limit on the same server narrows it further.")
        .merge!(MCP::ToolLimit::LIMITS_SCHEMA)
      param :base_config_item_ids, type: :array,
            description: "Config item ids (secrets / environment variables) every step of this workflow " \
                         "may read with get_config_item. Attach a credential here instead of writing it " \
                         "into step instructions. Replaces the whole list — read the current value with " \
                         "get_workflow first.",
            items: { type: "integer" }
      param :base_aws_oidc_role_ids, type: :array,
            description: "AWS role ids (list_aws_oidc_roles) from the project's Cloud access (OIDC) integration every step of this workflow " \
                         "may assume. An AWS role is production access: attach only what every step needs, " \
                         "and put a role only one step uses on that step. Replaces the whole list — read " \
                         "the current value with get_workflow first.",
            items: { type: "integer" }
      param :base_google_role_ids, type: :array,
            description: "Google role ids (list_google_roles) from the project's Cloud access (OIDC) " \
                         "integration every step of this workflow may get tokens for. Attach only what every " \
                         "step needs, and put a role only one step uses on that step. Replaces the whole " \
                         "list — read the current value with get_workflow first.",
            items: { type: "integer" }
      param :base_azure_role_ids, type: :array,
            description: "Azure role ids (list_azure_roles) from the project's Cloud access (OIDC) " \
                         "integration every step of this workflow may use. Attach only what every step needs, " \
                         "and put a role only one step uses on that step. Replaces the whole list — read the " \
                         "current value with get_workflow first.",
            items: { type: "integer" }
      param :base_integration_ids, type: :array,
            description: "Integration ids (list_integrations) of Coder, Slack or Teams every step of this " \
                         "workflow may act through. An integration is access to an external account: attach only " \
                         "what every step needs, and put one only a step uses on that step. Replaces the whole " \
                         "list — read the current value with get_workflow first.",
            items: { type: "integer" }
      param :base_tracker_ids, type: :array,
            description: "Tracker ids (list_trackers) the tracker_* tools of every step of this workflow may work " \
                         "with. A tracker is access to an external account: attach only what every step needs, and " \
                         "put one only a step uses on that step. Replaces the whole list — read the current value " \
                         "with get_workflow first.",
            items: { type: "integer" }
      param :base_page_ids, type: :array,
            description: "Page ids (list_pages) whose latest content every step of this workflow reads in " \
                         "/workspace/pages/<id>/content/. Replaces the whole list — read the current value with get_workflow first.",
            items: { type: "integer" }
      param :base_edit_page_ids, type: :array,
            description: "Page ids (list_pages) every step of this workflow may publish new versions of with " \
                         "page_publish. Replaces the whole list — read the current value with get_workflow first.",
            items: { type: "integer" }
      param :base_repository_ids, type: :array,
            description: "Repository ids cloned for every step of this workflow, each into /workspace/repo/<name>/. " \
                         "Replaces the whole list — read the current value with get_workflow first. " \
                         "Set repositories on the step instead when only some steps need code.",
            items: { type: "integer" }
      param :base_asset_ids, type: :array,
            description: "Asset ids mounted into every step of this workflow. Replaces the whole list — " \
                         "read the current value with get_workflow first.",
            items: { type: "integer" }
      param :inherit_all_project_resources, type: :boolean,
            description: "When true, every step is granted every resource in the project (AWS roles " \
                         "integrations and trackers excepted) and the base_* lists stop being the limit. Convenient for a workflow " \
                         "you trust, and the opposite of least privilege for one that installs or runs " \
                         "third-party code."
      param :base_version, type: :integer, description: "The workflow version you read (current_version_number). A newer one means someone else saved since, and the change is refused."
    end

    ATTRS = %i[name description].freeze
    # Base resources are not columns: they are the workflow's resource links,
    # written through merge_config! with the rest of its config.
    CONFIG_ATTRS = %i[base_tool_ids base_skill_ids base_mcp_server_ids base_repository_ids
                      base_config_item_ids base_aws_oidc_role_ids base_google_role_ids base_azure_role_ids base_integration_ids base_tracker_ids
                      base_page_ids base_edit_page_ids base_asset_ids].freeze
    # Same store, but a flag rather than a list: JSON config does no
    # ActiveRecord casting, so "false" would land as a truthy string.
    CONFIG_FLAGS = %i[inherit_all_project_resources].freeze

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      workflow = find_workflow!(project)

      attrs = ATTRS.each_with_object({}) { |k, h| h[k] = params[k] if params.key?(k) }
      config = CONFIG_ATTRS.each_with_object({}) { |k, h| h[k] = Array(params[k]).map(&:to_i) if params.key?(k) }
      CONFIG_FLAGS.each { |k| config[k] = ActiveModel::Type::Boolean.new.cast(params[k]) if params.key?(k) }
      if params.key?(:base_mcp_tool_limits)
        refusal = MCP::ToolLimit.unlimitable_error(params[:base_mcp_tool_limits])
        return error(refusal) if refusal

        config[:base_mcp_tool_limits] = params[:base_mcp_tool_limits]
      end
      return error("No fields to update") if attrs.empty? && config.empty?

      Versions.save!(workflow, actor: version_actor, base_version: base_version) do
        workflow.update!(attrs) if attrs.any?
        workflow.merge_config!(config) if config.any?
      end

      success(id: workflow.id, name: workflow.name, description: workflow.description,
              base_tool_ids: workflow.base_tool_ids, base_skill_ids: workflow.base_skill_ids,
              base_mcp_server_ids: workflow.base_mcp_server_ids,
              base_mcp_tool_limits: workflow.base_mcp_tool_limits,
              base_repository_ids: workflow.base_repository_ids,
              base_config_item_ids: workflow.base_config_item_ids,
              base_aws_oidc_role_ids: workflow.base_aws_oidc_role_ids,
              base_google_role_ids: workflow.base_google_role_ids,
              base_azure_role_ids: workflow.base_azure_role_ids,
              base_integration_ids: workflow.base_integration_ids,
              base_tracker_ids: workflow.base_tracker_ids,
              base_page_ids: workflow.base_page_ids, base_edit_page_ids: workflow.base_edit_page_ids,
              base_asset_ids: workflow.base_asset_ids,
              inherit_all_project_resources: workflow.inherit_all_project_resources,
              updated_fields: (attrs.keys + config.keys).map(&:to_s))
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to update workflow: #{e.message}")
    end
  end
end
