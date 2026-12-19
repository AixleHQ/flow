# frozen_string_literal: true

module PersonalTools
  class UpdateWorkflowStep < Base
    tool do
      display_name "Update Workflow Step"
      description "Update a workflow step's fields (name, instructions, agent, runtime, preferred model, " \
                  "reasoning effort, tools, skills, config items, AWS roles, deps, BMAD, repositories, assets, " \
                  "input and output file specs, " \
                  "failure action, retry count, skip policy). " \
                  "Read the step with get_workflow_step first — every id list here replaces the current one."
      audience :user
      tags :workflows
      param :project_id, type: :integer, description: "Project id.", required: true
      param :workflow_id, type: :integer, description: "Workflow id.", required: true
      param :step_id, type: :integer, description: "Step id.", required: true
      param :name, type: :string, description: "Updated name."
      param :instructions, type: :string, description: "Updated instructions (markdown)."
      param :agent_id, type: :integer, description: "Agent id to run this step."
      runtime = param :required_agent_runtime, type: :string,
                      description: "Runtime required for this step. Pass null to run on the run owner's runtime order again; " \
                                   "a step with a reasoning effort refuses that, so pass reasoning_effort: null with it.",
                      enum: Step::SUPPORTED_AGENT_RUNTIMES + [ nil ]
      runtime["type"] = %w[string null]
      model = param :preferred_model, type: :string,
                    description: "Model the step's CLI runs on. Pass null for the credential's default model; " \
                                 "a step with a reasoning effort refuses that, so pass reasoning_effort: null with " \
                                 "it. Set it together with reasoning_effort to change both at once."
      model["type"] = %w[string null]
      model["pattern"] = Step::MODEL_ID_JSON_PATTERN
      effort = param :reasoning_effort, type: :string,
                     description: "Reasoning effort the step's CLI runs at. Pass null for the CLI's default. " \
                                  "A level needs both required_agent_runtime and preferred_model set; without " \
                                  "either it is refused. Only the levels that runtime takes for that model are " \
                                  "accepted.",
                     enum: AgentRuntime.reasoning_effort_levels + [ nil ]
      effort["type"] = %w[string null]
      runner = param :runner_id, type: :integer,
                     description: "Id of the runner this step runs on. Pass null to run on the run's runner again, " \
                                  "which is the workflow's unless the launch picked another. Refused unless " \
                                  "external runners are enabled for the company."
      runner["type"] = %w[integer null]
      interface = param :interface, type: :string,
                        description: "How the step's sessions run: chat (the CLI driven over its protocol, read as a chat) " \
                         "or terminal (the CLI's own screen). Pass null to follow the profile setting of the person who runs it again.",
                        enum: Sessions::Chat::Bridge::INTERFACES + [ nil ]
      interface["type"] = %w[string null]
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
                         "get_workflow_step first. A server that stays on the list keeps its tool limit.",
            items: { type: "integer" }
      param(:mcp_tool_limits, type: :object,
                              description: MCP::ToolLimit.param_doc("mcp_server_ids", "get_workflow_step"))
        .merge!(MCP::ToolLimit::LIMITS_SCHEMA)
      param :repository_ids, type: :array,
            description: "Repository ids cloned for this step. Replaces the whole list.",
            items: { type: "integer" }
      param :asset_ids, type: :array,
            description: "Asset ids mounted for this step. Replaces the whole list.",
            items: { type: "integer" }
      param :input_asset_specs, type: :array,
            description: "Expected input files. Entries are required unless marked optional. Replaces the whole list.",
            items: { type: "object", additionalProperties: false,
                     properties: { name: { type: "string" }, required: { type: "boolean" },
                                   asset_type: { type: "string" } } }
      param :output_asset_specs, type: :array,
            description: "Expected output files or globs under /workspace/outputs. Replaces the whole list.",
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
            description: "Step ids this step depends on. " \
                         "The /workspace/outputs files of these steps, and of every step they run after, are copied " \
                         "into this step's /workspace/assets. " \
                         "Replaces the whole list — read the current value with get_workflow_step first.",
            items: { type: "integer" }
      param :bmad_enabled, type: :boolean, description: "Run this step with the BMAD method enabled."
      param :allow_non_interactive, type: :boolean, description: "Allow this step to run without a human in the loop."
      param :base_version, type: :integer, description: "The workflow version you read (current_version_number). A newer one means someone else saved since, and the change is refused."
    end

    UPDATABLE = %i[
      name instructions agent_id required_agent_runtime preferred_model reasoning_effort runner_id interface tool_ids skill_ids
      mcp_server_ids repository_ids asset_ids input_asset_specs output_asset_specs on_failure max_retries skip_policy
      config_item_ids aws_oidc_role_ids google_role_ids azure_role_ids integration_ids tracker_ids page_ids edit_page_ids depends_on_step_ids bmad_enabled allow_non_interactive
      mcp_tool_limits
    ].freeze

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      workflow = find_workflow!(project)
      step = find_step!(workflow)

      attrs = UPDATABLE.each_with_object({}) { |k, h| h[k] = params[k] if params.key?(k) }
      return error("No fields to update") if attrs.empty?
      if attrs.key?(:mcp_tool_limits) && (refusal = MCP::ToolLimit.unlimitable_error(attrs[:mcp_tool_limits]))
        return error(refusal)
      end
      if attrs.key?(:runner_id) && (refusal = Runners::Interface.step_selection_error(workflow, step.runner_id, attrs[:runner_id]))
        return error(refusal)
      end

      Versions.save!(workflow, actor: version_actor, base_version: base_version) { step.update!(attrs) }
      success(id: step.id, name: step.name, updated_fields: attrs.keys.map(&:to_s))
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to update step: #{e.message}")
    end
  end
end
