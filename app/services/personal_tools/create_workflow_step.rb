# frozen_string_literal: true

module PersonalTools
  class CreateWorkflowStep < Base
    tool do
      display_name "Create Workflow Step"
      description "Add a step to a workflow, wiring included. Steps run in position order unless dependencies say otherwise."
      audience :user
      tags :workflows
      param :project_id, type: :integer, description: "Project id.", required: true
      param :workflow_id, type: :integer, description: "Workflow id.", required: true
      param :name, type: :string, description: "Step name.", required: true
      param :instructions, type: :string, description: "Task-specific instructions (markdown)."
      param :agent_id, type: :integer, description: "Agent id to run this step."
      runtime = param :required_agent_runtime, type: :string,
                      description: "Runtime required for this step. Omit or pass null to run on the first runtime in the run owner's order that can start.",
                      enum: Step::SUPPORTED_AGENT_RUNTIMES + [ nil ]
      runtime["type"] = %w[string null]
      model = param :preferred_model, type: :string,
                    description: "Model the step's CLI runs on. Omit or pass null for the credential's default " \
                                 "model. A reasoning effort needs a model set here, and is checked against it."
      model["type"] = %w[string null]
      model["pattern"] = Step::MODEL_ID_JSON_PATTERN
      effort = param :reasoning_effort, type: :string,
                     description: "Reasoning effort the step's CLI runs at. Omit or pass null for the CLI's " \
                                  "default. A level needs both required_agent_runtime and preferred_model set; " \
                                  "without either it is refused. Only the levels that runtime takes for that " \
                                  "model are accepted; see the runtime registry for which those are.",
                     enum: AgentRuntime.reasoning_effort_levels + [ nil ]
      effort["type"] = %w[string null]
      runner = param :runner_id, type: :integer,
                     description: "Id of the runner this step runs on. Omit or pass null to run on the run's " \
                                  "runner, which is the workflow's unless the launch picked another. Refused unless " \
                                  "external runners are enabled for the company."
      runner["type"] = %w[integer null]
      interface = param :interface, type: :string,
                        description: "How the step's sessions run: chat (the CLI driven over its protocol, read as a chat) " \
                         "or terminal (the CLI's own screen). Omit or pass null to follow the profile setting of the person who runs it.",
                        enum: Sessions::Chat::Bridge::INTERFACES + [ nil ]
      interface["type"] = %w[string null]
      param :position, type: :integer, description: "0-based position; auto-assigned if omitted."
      param :tool_ids, type: :array,
            description: "Tool ids available in this step. Replaces the whole list — read the current value " \
                         "with get_workflow_step first.",
            items: { type: "integer" }
      param :skill_ids, type: :array,
            description: "Skill ids injected into context. Replaces the whole list — read the current value " \
                         "with get_workflow_step first.",
            items: { type: "integer" }
      param :mcp_server_ids, type: :array,
            description: "MCP server ids. Replaces the whole list — read the current value with " \
                         "get_workflow_step first.",
            items: { type: "integer" }
      param(:mcp_tool_limits, type: :object,
                              description: MCP::ToolLimit.param_doc("mcp_server_ids", "get_workflow_step"))
        .merge!(MCP::ToolLimit::LIMITS_SCHEMA)
      param :repository_ids, type: :array,
            description: "Repository ids cloned for this step.",
            items: { type: "integer" }
      param :asset_ids, type: :array,
            description: "Asset ids mounted for this step.",
            items: { type: "integer" }
      param :input_asset_specs, type: :array,
            description: "Expected input files. Entries are required unless marked optional.",
            items: { type: "object", additionalProperties: false,
                     properties: { name: { type: "string" }, required: { type: "boolean" },
                                   asset_type: { type: "string" } } }
      param :output_asset_specs, type: :array,
            description: "Expected output files or globs under /workspace/outputs.",
            items: { type: "object", additionalProperties: false,
                     properties: { name: { type: "string" }, required: { type: "boolean" },
                                   asset_type: { type: "string" }, name_pattern: { type: "string" },
                                   min_size: { type: "integer" },
                                   required_sections: { type: "array", items: { type: "string" } } } }
      param :on_failure, type: :string, description: "Action when the step fails.", enum: Step.on_failure.values
      param(:max_retries, type: :integer,
            description: "How many times a failed step starts again when on_failure is retry. " \
                         "With retry, 0 is saved as 1.")
        .merge!("minimum" => 0, "maximum" => Step::MAX_RETRIES)
      param :skip_policy, type: :string, description: "When to skip this step.", enum: Step.skip_policy.values
      param :config_item_ids, type: :array,
            description: "Config item ids (secrets / environment variables) this step's agent may read with " \
                         "get_config_item. Attach a credential here instead of writing it into the " \
                         "instructions. Replaces the whole list — read the current value with " \
                         "get_workflow_step first.",
            items: { type: "integer" }
      param :aws_oidc_role_ids, type: :array,
            description: "AWS role ids (list_aws_oidc_roles) from the project's Cloud access (OIDC) integration this step may assume, each " \
                         "a named profile in the step's ~/.aws/config. An AWS role is production access: " \
                         "attach only the roles this step needs. Replaces the whole list — read the " \
                         "current value with get_workflow_step first.",
            items: { type: "integer" }
      param :google_role_ids, type: :array,
            description: "Google role ids (list_google_roles) from the project's Cloud access (OIDC) " \
                         "integration this step may get tokens for with `aixle-google-token --role <name>`. " \
                         "A role reaches whatever its account can: attach only the roles this step needs. " \
                         "Replaces the whole list — read the current value with get_workflow_step first.",
            items: { type: "integer" }
      param :azure_role_ids, type: :array,
            description: "Azure role ids (list_azure_roles) from the project's Cloud access (OIDC) " \
                         "integration this step may use with `aixle-azure-token --role <name>`. A role reaches " \
                         "whatever its Entra identity can: attach only the roles this step needs. Replaces the " \
                         "whole list — read the current value with get_workflow_step first.",
            items: { type: "integer" }
      param :integration_ids, type: :array,
            description: "Integration ids (list_integrations) of Coder, Slack or Teams this step may act through, " \
                         "in addition to the workflow's own list. An integration is access to an external account: attach " \
                         "only what this step needs. Replaces the whole list — read the current value with " \
                         "get_workflow_step first.",
            items: { type: "integer" }
      param :tracker_ids, type: :array,
            description: "Tracker ids (list_trackers) this step's tracker_* tools may work with, in addition to the " \
                         "workflow's own list. A tracker is access to an external account: attach only what this " \
                         "step needs. Replaces the whole list — read the current value with get_workflow_step first.",
            items: { type: "integer" }
      param :page_ids, type: :array,
            description: "Page ids (list_pages) whose latest content this step reads in /workspace/pages/<id>/content/, " \
                         "in addition to the workflow's own list. Replaces the whole list — read the current value " \
                         "with get_workflow_step first.",
            items: { type: "integer" }
      param :edit_page_ids, type: :array,
            description: "Page ids (list_pages) this step may publish new versions of with page_publish, in addition " \
                         "to the workflow's own list. Pages a run or its task made are editable without being listed. " \
                         "Replaces the whole list — read the current value with get_workflow_step first.",
            items: { type: "integer" }
      param :depends_on_step_ids, type: :array,
            description: "Step ids this step depends on; they must already exist. " \
                         "The /workspace/outputs files of these steps, and of every step they run after, are copied " \
                         "into this step's /workspace/assets. " \
                         "Replaces the whole list — read the current value with get_workflow_step first.",
            items: { type: "integer" }
      param :bmad_enabled, type: :boolean, description: "Run this step with the BMAD method enabled."
      param :allow_non_interactive, type: :boolean, description: "Allow this step to run without a human in the loop."
      param :base_version, type: :integer, description: "The workflow version you read (current_version_number). A newer one means someone else saved since, and the change is refused."
    end

    OPTIONAL = %i[required_agent_runtime preferred_model reasoning_effort runner_id interface tool_ids skill_ids mcp_server_ids
                repository_ids asset_ids input_asset_specs output_asset_specs on_failure max_retries skip_policy
                config_item_ids aws_oidc_role_ids google_role_ids azure_role_ids integration_ids tracker_ids page_ids edit_page_ids depends_on_step_ids bmad_enabled allow_non_interactive
                mcp_tool_limits].freeze

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      workflow = Workflow.editable_for_project(project).find_by(id: params[:workflow_id])
      return error("Workflow not found in this project") unless workflow

      if params.key?(:runner_id) && (refusal = Runners::Interface.step_selection_error(workflow, nil, params[:runner_id]))
        return error(refusal)
      end

      if params.key?(:mcp_tool_limits) && (refusal = MCP::ToolLimit.unlimitable_error(params[:mcp_tool_limits]))
        return error(refusal)
      end

      position = params[:position] || (workflow.steps.maximum(:position).to_i + 1)
      step = nil
      Versions.save!(workflow, actor: version_actor, base_version: base_version) do
        step = workflow.steps.create!(
          { name: params[:name], position: position,
            instructions: params[:instructions], agent_id: params[:agent_id] }.merge(wiring)
        )
      end
      success(id: step.id, workflow_id: workflow.id, name: step.name, position: step.position,
              tool_ids: step.tool_ids, skill_ids: step.skill_ids, mcp_server_ids: step.mcp_server_ids,
              mcp_tool_limits: step.mcp_tool_limits,
              repository_ids: step.repository_ids, asset_ids: step.asset_ids,
              input_asset_specs: step.input_asset_specs, output_asset_specs: step.output_asset_specs,
              on_failure: step.on_failure.to_s, max_retries: step.max_retries, skip_policy: step.skip_policy.to_s,
              config_item_ids: step.config_item_ids, aws_oidc_role_ids: step.aws_oidc_role_ids,
              google_role_ids: step.google_role_ids,
              azure_role_ids: step.azure_role_ids,
              integration_ids: step.integration_ids, tracker_ids: step.tracker_ids,
              page_ids: step.page_ids, edit_page_ids: step.edit_page_ids,
              depends_on_step_ids: step.depends_on_step_ids, bmad_enabled: step.bmad_enabled,
              allow_non_interactive: step.allow_non_interactive,
              required_agent_runtime: step.required_agent_runtime, preferred_model: step.preferred_model,
              reasoning_effort: step.reasoning_effort, runner_id: step.runner_id, interface: step.interface&.to_s)
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to create step: #{e.message}")
    end

    private

    def wiring
      OPTIONAL.each_with_object({}) { |k, h| h[k] = params[k] if params.key?(k) }
    end
  end
end
