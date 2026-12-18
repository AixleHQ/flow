# frozen_string_literal: true

module PersonalTools
  class GetWorkflowStep < Base
    tool do
      display_name "Get Workflow Step"
      description "Return one workflow step with every wiring field (agent, tools, skills, MCP servers, " \
                  "config items, AWS roles, dependencies, BMAD, retries, failure and skip policy, preferred model, " \
                  "reasoning effort, runner, " \
                  "asset specs) and its sub-steps. get_workflow already carries instructions in full; " \
                  "this adds the fields it leaves out."
      audience :user
      tags :workflows
      read_only
      param :project_id, type: :integer, description: "Project id.", required: true
      param :workflow_id, type: :integer, description: "Workflow id.", required: true
      param :step_id, type: :integer, description: "Step id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :show?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      workflow = find_workflow!(project)
      step = find_step!(workflow)

      success(id: step.id, workflow_id: workflow.id, name: step.name, position: step.position,
              workflow_version_number: workflow.current_version_number,
              instructions: step.instructions,
              agent: step.agent && { id: step.agent.id, title: step.agent.title },
              tool_ids: step.tool_ids, skill_ids: step.skill_ids, mcp_server_ids: step.mcp_server_ids,
              mcp_tool_limits: step.mcp_tool_limits,
              config_item_ids: step.config_item_ids, aws_oidc_role_ids: step.aws_oidc_role_ids,
              google_role_ids: step.google_role_ids,
              azure_role_ids: step.azure_role_ids,
              integration_ids: step.integration_ids, tracker_ids: step.tracker_ids,
              page_ids: step.page_ids, edit_page_ids: step.edit_page_ids,
              depends_on_step_ids: step.depends_on_step_ids,
              bmad_enabled: step.bmad_enabled, allow_non_interactive: step.allow_non_interactive,
              max_retries: step.max_retries, on_failure: step.on_failure.to_s,
              skip_policy: step.skip_policy.to_s, preferred_model: step.preferred_model,
              required_agent_runtime: step.required_agent_runtime,
              reasoning_effort: step.reasoning_effort, runner_id: step.runner_id,
              interface: step.interface&.to_s,
              repository_ids: step.repository_ids,
              input_asset_specs: step.input_asset_specs, output_asset_specs: step.output_asset_specs,
              asset_ids: step.asset_ids,
              sub_steps: sub_steps(step))
    end

    private

    def sub_steps(step)
      step.sub_steps.active.order(:position).map do |ss|
        { id: ss.id, name: ss.name, position: ss.position, required: ss.required,
          instructions: ss.instructions }
      end
    end
  end
end
