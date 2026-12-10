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
      returns "ToolOutputs::StepResource"
      param :project_id, type: :integer, description: "Project id.", required: true
      param :workflow_id, type: :integer, description: "Workflow id.", required: true
      param :step_id, type: :integer, description: "Step id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :show?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      workflow = find_workflow!(project)
      step = find_step!(workflow)

      success(ToolOutputs::StepResource.new(step).to_h)
    end
  end
end
